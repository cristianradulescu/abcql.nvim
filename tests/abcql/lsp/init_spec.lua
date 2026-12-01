local MySQLAdapter = require("abcql.db.adapter.mysql")
local SQLiteAdapter = require("abcql.db.adapter.sqlite")

local function sql_buffer(lines)
  local buf = vim.api.nvim_create_buf(true, false)
  -- Named like a real file so textDocument URIs resolve back to this buffer
  vim.api.nvim_buf_set_name(buf, vim.fn.tempname() .. ".sql")
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines or { "SELECT id FROM t;" })
  return buf
end

describe("LSP client config and handover", function()
  local LSP, Backend
  local original_start, original_command_path, original_notify
  local started

  local function datasource()
    return {
      name = "dev",
      adapter = MySQLAdapter.new({
        host = "db",
        port = 3306,
        user = "app",
        password = "s3cret",
        database = "shop",
        options = {},
      }),
    }
  end

  before_each(function()
    package.loaded["abcql.lsp"] = nil
    LSP = require("abcql.lsp")
    Backend = require("abcql.backend")
    original_start, original_command_path, original_notify = vim.lsp.start, Backend.command_path, vim.notify
    vim.notify = function() end
    Backend.command_path = function(command)
      assert.are.equal("lsp", command)
      return "/opt/abcql-backend", nil
    end
    started = nil
    vim.lsp.start = function(config, opts)
      started = { config = config, opts = opts }
      return nil
    end
  end)

  after_each(function()
    vim.lsp.start, Backend.command_path, vim.notify = original_start, original_command_path, original_notify
  end)

  it("starts abcql-backend lsp with only non-secret settings in the LSP config", function()
    local buf = sql_buffer()
    local handover_exists, handover
    vim.lsp.start = function(config, opts)
      started = { config = config, opts = opts }
      handover = config.cmd_env[LSP.CONNECTION_FILE_ENV]
      handover_exists = vim.uv.fs_stat(handover) ~= nil
      return nil
    end
    local err
    LSP.start(buf, datasource(), function(e)
      err = e
    end)

    local config = started.config
    assert.are.same({ "/opt/abcql-backend", "lsp" }, config.cmd)
    assert.are.equal("abcql-lsp", config.name)
    assert.are.same(
      { datasource = "dev", engine = "mysql", database = "shop", lint_dangerous = true },
      config.init_options
    )
    assert.are.same({ datasource = "dev" }, config.settings)
    assert.is_function(config.commands["abcql.run"])
    assert.is_function(config.commands["abcql.browse"])
    assert.are.equal(buf, started.opts.bufnr)
    -- Only the handover path goes in the environment; nothing secret is in what the LSP log records
    assert.are.same({ LSP.CONNECTION_FILE_ENV }, vim.tbl_keys(config.cmd_env))
    local logged = vim.inspect({ config.init_options, config.settings, config.cmd, config.cmd_env })
    assert.is_nil(logged:find("s3cret", 1, true))

    assert.is_true(handover_exists)
    assert.are.equal(LSP.handover_dir(), vim.fn.fnamemodify(handover, ":h"))
    -- The client failed to start, so the file is gone
    assert.is_nil(vim.uv.fs_stat(handover))
    assert.are.equal("Failed to start the language server", err)
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  it("writes the connection request, password included, to a private file", function()
    local path = assert(LSP.write_handover(datasource()))
    local stat = vim.uv.fs_stat(path)
    assert.are.equal(384, bit.band(stat.mode, 511)) -- 0600
    assert.are.equal(448, bit.band(vim.uv.fs_stat(LSP.handover_dir()).mode, 511)) -- 0700
    local request = vim.json.decode(table.concat(vim.fn.readfile(path), "\n"))
    os.remove(path)
    assert.are.equal("s3cret", request.password)
    assert.are.equal("mysql", request.engine)
    assert.are.equal("shop", request.database)
    assert.is_nil(request.sql)
    assert.is_nil(request.max_rows)
  end)

  it("reports a stale backend without writing a handover file", function()
    Backend.command_path = function()
      return nil, "abcql-backend is 0.9.0, abcql.nvim is 1.0.0"
    end
    local err
    LSP.start(sql_buffer(), datasource(), function(e)
      err = e
    end)
    assert.are.equal("abcql-backend is 0.9.0, abcql.nvim is 1.0.0", err)
    assert.is_nil(started)
  end)

  it("reports a credential that can't be resolved", function()
    local ds = datasource()
    ds.adapter.build_backend_request = function()
      return nil, "Failed to resolve keyring secret: locked"
    end
    local err
    LSP.start(sql_buffer(), ds, function(e)
      err = e
    end)
    assert.are.equal("Failed to resolve keyring secret: locked", err)
    assert.is_nil(started)
  end)

  it("says no server runs for a datasource without a client", function()
    local err
    LSP.request("nowhere", "abcql/schemaStatus", nil, function(e)
      err = e
    end)
    assert.are.equal("no language server is running for nowhere", err)
  end)
end)

-- End-to-end with the real server on a SQLite file; needs `make build`.
local backend_path = vim.fn.fnamemodify("bin/abcql-backend", ":p")
local describe_backend = vim.fn.executable(backend_path) == 1 and describe or pending

describe_backend("LSP client with abcql-backend lsp", function()
  local LSP, path, original_notify, notified

  local function datasource(name, file)
    return { name = name, adapter = SQLiteAdapter.new({ path = file or path, database = "main", options = {} }) }
  end

  local function wait_loaded(name)
    local status
    vim.wait(5000, function()
      LSP.schema_status(name, function(s)
        status = s
      end)
      return status ~= nil and status.status ~= "loading"
    end, 50)
    return status
  end

  local function request(client, buf, method, params)
    local result, done = nil, false
    client:request(method, params, function(err, res)
      assert.is_nil(err)
      result, done = res, true
    end, buf)
    vim.wait(5000, function()
      return done
    end)
    assert.is_true(done, "timed out waiting for " .. method)
    return result
  end

  before_each(function()
    package.loaded["abcql.lsp"] = nil
    LSP = require("abcql.lsp")
    original_notify = vim.notify
    notified = {}
    vim.notify = function(msg, level)
      table.insert(notified, { msg = msg, level = level })
    end
    path = vim.fn.tempname() .. ".db"
    vim.fn.writefile({}, path)
    local adapter = datasource("setup").adapter
    for _, sql in ipairs({
      "CREATE TABLE customers (id INTEGER PRIMARY KEY, name TEXT)",
      "CREATE TABLE orders (id INTEGER PRIMARY KEY, customer_id INTEGER REFERENCES customers(id))",
    }) do
      local _, err = adapter:execute_query(sql, nil)
      assert.is_nil(err)
    end
  end)

  after_each(function()
    vim.notify = original_notify
    vim.fn.delete(path)
  end)

  it(
    "shares one server between buffers of a datasource, deletes the handover and stops with the last buffer",
    function()
      local ds = datasource("shared")
      local a, b = sql_buffer(), sql_buffer()
      LSP.start(a, ds, function(err)
        assert.is_nil(err)
      end)
      LSP.start(b, ds, function(err)
        assert.is_nil(err)
      end)

      local client_id = LSP.get_client_id("shared")
      local client = assert(vim.lsp.get_client_by_id(client_id))
      vim.wait(5000, function()
        return client.initialized
      end)
      assert.is_true(client.initialized)
      assert.is_nil(vim.uv.fs_stat(client.config.cmd_env[LSP.CONNECTION_FILE_ENV]))
      assert.is_true(vim.lsp.buf_is_attached(a, client_id))
      assert.is_true(vim.lsp.buf_is_attached(b, client_id))
      assert.are.equal(1, #vim.lsp.get_clients({ name = "abcql-lsp" }))

      LSP.stop(a)
      assert.is_true(LSP.is_running(b))
      LSP.stop(b)
      vim.wait(5000, function()
        return vim.lsp.get_client_by_id(client_id) == nil
      end)
      assert.is_nil(LSP.get_client_id("shared"))
      assert.is_false(LSP.is_running(b))
      vim.api.nvim_buf_delete(a, { force = true })
      vim.api.nvim_buf_delete(b, { force = true })
    end
  )

  it("completes, diagnoses, refreshes and follows through the server", function()
    local buf = sql_buffer({ "SELECT  FROM orders;", "SELECT * FROM ghost;" })
    LSP.start(buf, datasource("live"), function() end)
    assert.are.equal("loaded", wait_loaded("live").status)
    local client = assert(vim.lsp.get_client_by_id(LSP.get_client_id("live")))

    local items = request(client, buf, "textDocument/completion", {
      textDocument = { uri = vim.uri_from_bufnr(buf) },
      position = { line = 0, character = 7 },
    })
    local labels = vim.tbl_map(function(item)
      return item.label
    end, items)
    assert.is_true(vim.tbl_contains(labels, "customer_id"))

    vim.wait(5000, function()
      return #vim.diagnostic.get(buf) > 0
    end)
    local diagnostics = vim.diagnostic.get(buf)
    assert.are.equal(1, #diagnostics)
    assert.are.equal(1, diagnostics[1].lnum)
    assert.is_not_nil(diagnostics[1].message:find("Unknown table 'ghost'", 1, true))

    local refreshed
    LSP.refresh_schema("live", function(err)
      refreshed = err or "ok"
    end)
    vim.wait(5000, function()
      return refreshed ~= nil
    end)
    assert.are.equal("ok", refreshed)

    local targets
    require("abcql.db.follow").targets(
      datasource("live"),
      "main",
      "SELECT * FROM orders",
      { headers = { "id", "customer_id" }, rows = { { "1", "7" } } },
      1,
      2,
      function(t)
        targets = t
      end
    )
    vim.wait(5000, function()
      return targets ~= nil
    end)
    assert.are.equal(1, #targets)
    assert.are.equal("orders.customer_id → customers.id", targets[1].label)
    assert.are.equal('SELECT * FROM "customers" WHERE "id" = 7', targets[1].sql)

    LSP.stop(buf)
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  it("reports a schema that fails to load", function()
    local buf = sql_buffer()
    LSP.start(buf, datasource("broken", path .. ".missing"), function() end)
    assert.are.equal("error", wait_loaded("broken").status)
    vim.wait(1000, function()
      return #vim.tbl_filter(function(n)
        return n.level == vim.log.levels.ERROR
      end, notified) > 0
    end)
    local errors = vim.tbl_filter(function(n)
      return n.level == vim.log.levels.ERROR
    end, notified)
    assert.are.equal(1, #errors)
    assert.is_not_nil(errors[1].msg:find("failed to load the schema of broken", 1, true))
    LSP.stop(buf)
    vim.api.nvim_buf_delete(buf, { force = true })
  end)
end)
