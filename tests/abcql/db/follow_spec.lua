-- The foreign keys and their SQL come from the language server (abcql/follow, tested in
-- backend/internal/lsp/follow_test.go); this checks what Lua does with them.
local Follow = require("abcql.db.follow")

describe("Follow", function()
  local datasource, LSP, original_request, requests, response

  local target = {
    label = "orders.customer_id → Customers.id",
    database = "shop",
    table = "orders",
    ref_database = "shop",
    ref_table = "Customers",
    columns = { "customer_id" },
    ref_columns = { "id" },
    col_indices = { 1 },
    sql = "SELECT * FROM `Customers` WHERE `id` = 42",
  }

  before_each(function()
    datasource = { name = "dev", adapter = { config = { database = "shop" } } }
    LSP = require("abcql.lsp")
    original_request = LSP.request
    requests = {}
    response = { err = nil, result = { schema_status = "loaded", targets = { target } } }
    LSP.request = function(name, method, params, callback)
      table.insert(requests, { name = name, method = method, params = params })
      callback(response.err, response.result)
    end
  end)

  after_each(function()
    LSP.request = original_request
  end)

  describe("targets", function()
    it("asks the datasource's server about the cell, with a 0-based column", function()
      local got
      local results = { headers = { "id", "customer_id" }, rows = { { "7", "42" } } }
      Follow.targets(datasource, "shop", "SELECT * FROM orders", results, 1, 2, function(t)
        got = t
      end)
      assert.are.same({
        name = "dev",
        method = "abcql/follow",
        params = {
          query = "SELECT * FROM orders",
          database = "shop",
          headers = { "id", "customer_id" },
          column = 1,
          row = { "7", "42" },
          typed_nulls = true,
        },
      }, requests[1])
      assert.are.same({ target }, got)
    end)

    it("reports a schema that isn't loaded, or no server", function()
      local results = { headers = { "id" }, rows = { { "7" } } }
      for _, r in ipairs({
        { err = nil, result = { schema_status = "loading", targets = {} } },
        { err = "no language server is running for dev", result = nil },
      }) do
        response = r
        local got, err = "unset", nil
        Follow.targets(datasource, "shop", "SELECT * FROM orders", results, 1, 1, function(t, e)
          got, err = t, e
        end)
        assert.is_nil(got)
        assert.is_not_nil(err)
      end
    end)

    it("doesn't ask without a query", function()
      local got
      Follow.targets(datasource, "shop", nil, { headers = { "id" }, rows = { { "1" } } }, 1, 1, function(t)
        got = t
      end)
      assert.are.same({}, got)
      assert.are.equal(0, #requests)
    end)
  end)

  describe("preview_lines", function()
    it("lists every column of the referenced row, aligned", function()
      local result = {
        headers = { "id", "code", "a", "b", "c", "d" },
        rows = { { "42", "multi\nline", "1", vim.NIL, "3", "4" } },
      }
      assert.are.same({
        "→ orders.customer_id → Customers.id",
        "  id    42",
        "  code  multi ↵ line",
        "  a     1",
        "  b     NULL",
        "  c     3",
        "  d     4",
      }, Follow.preview_lines(target, result, nil, 80))
    end)

    it("cuts values so each line fits the width", function()
      local result = { headers = { "id", "title" }, rows = { { "42", "Lorem ipsum dolor sit amet" } } }
      local lines = Follow.preview_lines(target, result, nil, 20)
      assert.are.same({ "  id     42", "  title  Lorem ipsu…" }, { lines[2], lines[3] })
      assert.are.equal(20, vim.fn.strdisplaywidth(lines[3]))
    end)

    it("returns the byte range of each column name", function()
      local result = { headers = { "id", "name" }, rows = { { "42", "Alice" } } }
      local _, names = Follow.preview_lines(target, result, nil, 80)
      assert.are.same({
        { line = 2, col_start = 2, col_end = 4 },
        { line = 3, col_start = 2, col_end = 6 },
      }, names)
    end)

    it("says when no row is referenced", function()
      local lines = Follow.preview_lines(target, { headers = { "id" }, rows = {} }, nil, 80)
      assert.are.equal("  (no referenced row found)", lines[2])
    end)

    it("shows the error", function()
      local lines = Follow.preview_lines(target, nil, "boom\nagain", 80)
      assert.are.equal("  boom again", lines[2])
    end)
  end)

  describe("preview", function()
    local Query, original_execute

    before_each(function()
      Query = require("abcql.db.query")
      original_execute = Query.execute_async
    end)

    after_each(function()
      Query.execute_async = original_execute
    end)

    it("fetches the referenced row, one row only", function()
      local sent, got
      Query.execute_async = function(adapter, sql, callback, opts)
        sent = { sql = sql, opts = opts }
        callback({ headers = { "id" }, rows = { { "42" } } }, nil)
      end
      local results = { headers = { "id", "customer_id" }, rows = { { "7", "42" } } }
      Follow.preview(datasource, "shop", "SELECT * FROM orders", results, 1, 2, 80, function(lines)
        got = lines
      end)
      assert.are.equal("SELECT * FROM `Customers` WHERE `id` = 42", sent.sql)
      assert.are.same({ max_rows = 1 }, sent.opts)
      assert.are.same({ "→ orders.customer_id → Customers.id", "  id  42" }, got)
    end)

    it("does nothing for a column that is not a foreign key, a NULL key or no schema", function()
      Query.execute_async = function()
        error("should not run")
      end
      local results = { headers = { "id", "customer_id" }, rows = { { "7", "NULL" } } }
      local null_key = vim.tbl_extend("force", target, { sql = vim.NIL, error = "customer_id is NULL" })
      for _, r in ipairs({
        { result = { schema_status = "loaded", targets = {} } },
        { result = { schema_status = "loaded", targets = { null_key } } },
        { result = { schema_status = "error", targets = {} } },
        { err = "no language server is running for dev" },
      }) do
        response = r
        Follow.preview(datasource, "shop", "SELECT * FROM orders", results, 1, 2, 80, function()
          error("should not call back")
        end)
      end
    end)
  end)

  describe("follow", function()
    local original_run, original_notify, original_select, message

    before_each(function()
      local Query = require("abcql.db.query")
      original_run, original_notify, original_select = Query.run, vim.notify, vim.ui.select
      message = nil
      vim.notify = function(msg)
        message = msg
      end
    end)

    after_each(function()
      require("abcql.db.query").run = original_run
      vim.notify, vim.ui.select = original_notify, original_select
    end)

    local results = { headers = { "id", "customer_id" }, rows = { { "7", "42" } } }

    it("runs the SELECT through Query.run without a confirmation", function()
      local ran
      require("abcql.db.query").run = function(sql, ds, opts)
        ran = { sql = sql, ds = ds, opts = opts }
      end
      Follow.follow(datasource, "shop", "SELECT * FROM orders", results, 1, 2)
      assert.are.equal("SELECT * FROM `Customers` WHERE `id` = 42", ran.sql)
      assert.are.equal(datasource, ran.ds)
      assert.are.same({ confirm = false }, ran.opts)
    end)

    it("asks which key to follow when there are several", function()
      local other = vim.tbl_extend("force", target, { label = "invoices.customer_id → Customers.id" })
      response.result.targets = { target, other }
      local offered, ran
      vim.ui.select = function(items, opts, on_choice)
        offered = vim.tbl_map(opts.format_item, items)
        on_choice(items[2])
      end
      require("abcql.db.query").run = function(sql)
        ran = sql
      end
      Follow.follow(datasource, "shop", "SELECT * FROM orders o JOIN invoices i", results, 1, 2)
      assert.are.same({ "orders.customer_id → Customers.id", "invoices.customer_id → Customers.id" }, offered)
      assert.are.equal(target.sql, ran)
    end)

    it("says so when the column is not a foreign key, the key is NULL or the schema isn't loaded", function()
      require("abcql.db.query").run = function()
        error("should not run")
      end
      response.result.targets = {}
      Follow.follow(datasource, "shop", "SELECT * FROM orders", results, 1, 1)
      assert.are.equal("abcql: id is not a foreign key of the queried tables", message)

      response.result.targets =
        { vim.tbl_extend("force", target, { sql = vim.NIL, error = "customer_id is NULL, it references nothing" }) }
      Follow.follow(datasource, "shop", "SELECT * FROM orders", results, 1, 2)
      assert.are.equal("abcql: customer_id is NULL, it references nothing", message)

      response = { err = "no language server is running for dev" }
      Follow.follow(datasource, "shop", "SELECT * FROM orders", results, 1, 2)
      assert.are.equal("abcql: schema of dev is not loaded (attach a buffer or :AbcqlSchemaRefresh)", message)
    end)
  end)
end)
