--- The SQL language server client. The server is `abcql-backend lsp`, a separate process per
--- datasource (completion, hover, symbols, code actions, diagnostics, the schema cache and
--- foreign-key follow resolution live there); this module starts and stops it, attaches buffers,
--- hands it the connection credentials and runs the `abcql.run`/`abcql.browse` code-action
--- commands, which stay client-side.
---
--- Credentials never travel in LSP messages (the LSP log records them at DEBUG level) or in the
--- environment (`/proc/<pid>/environ` keeps it): the connection request is written to a 0600 file
--- in a 0700 directory under `stdpath("run")`, and only its path goes in `cmd_env`
--- (`ABCQL_CONNECTION_FILE`). The server deletes the file while answering `initialize`; this
--- module deletes it too when the client fails to start or exits.
---@class abcql.LSP
local LSP = {}

LSP.CLIENT_NAME = "abcql-lsp"
LSP.CONNECTION_FILE_ENV = "ABCQL_CONNECTION_FILE"

---@type table<string, number> Client id by datasource name
local clients = {}
---@type table<number, string> Datasource name by attached buffer
local buffers = {}
---@type number Makes handover file names unique within the session
local handover_count = 0

--- Directory of the handover files
--- @return string
function LSP.handover_dir()
  return vim.fn.stdpath("run") .. "/abcql"
end

--- Write a datasource's connection request (password included) to a private handover file.
--- @param datasource Datasource
--- @return string|nil path
--- @return string|nil err
function LSP.write_handover(datasource)
  local request, err = datasource.adapter:build_backend_request(nil, { max_rows = 0 })
  if not request then
    return nil, err
  end
  request.sql = nil
  request.max_rows = nil

  local Fs = require("abcql.fs")
  local dir = LSP.handover_dir()
  local ok, dir_err = Fs.ensure_private_dir(dir)
  if not ok then
    return nil, dir_err
  end
  handover_count = handover_count + 1
  local path = string.format("%s/connection-%d-%d-%d.json", dir, vim.fn.getpid(), handover_count, vim.uv.hrtime())
  local written, write_err = Fs.write_private(path, vim.json.encode(request))
  if not written then
    return nil, write_err
  end
  return path, nil
end

--- Commands exposed to the client for code actions
---@param datasource Datasource
---@return table<string, fun(command: table, ctx: table)>
local function build_commands(datasource)
  return {
    ["abcql.run"] = function(command)
      local arg = command.arguments and command.arguments[1] or {}
      local ok, bufnr = pcall(vim.uri_to_bufnr, arg.uri or "")
      if not ok or not arg.line then
        return
      end
      require("abcql.db.query").execute_at_line(bufnr, arg.line, datasource)
    end,
    ["abcql.browse"] = function(command)
      local arg = command.arguments and command.arguments[1] or {}
      local ok, bufnr = pcall(vim.uri_to_bufnr, arg.uri or "")
      if arg.sql then
        require("abcql.db.query").run(arg.sql, datasource, { confirm = false, bufnr = ok and bufnr or nil })
      end
    end,
  }
end

--- Report the end of a schema load (`abcql/schemaLoaded`, pushed by the server)
--- @param datasource_name string
--- @param result { status: string, error: string|nil }|nil
local function on_schema_loaded(datasource_name, result)
  if type(result) ~= "table" or not result.error or result.error == vim.NIL then
    return
  end
  if result.status == "loaded" then
    vim.notify(
      string.format("abcql: schema of %s loaded partially: %s", datasource_name, result.error),
      vim.log.levels.WARN
    )
  else
    vim.notify(
      string.format("abcql: failed to load the schema of %s: %s", datasource_name, result.error),
      vim.log.levels.ERROR
    )
  end
end

--- The live client of a datasource
--- @param datasource_name string
--- @return vim.lsp.Client|nil
local function live_client(datasource_name)
  local id = clients[datasource_name]
  local client = id and vim.lsp.get_client_by_id(id)
  if client and not client:is_stopped() then
    return client
  end
  clients[datasource_name] = nil
  return nil
end

--- Start a datasource's server and attach the buffer to it
--- @param bufnr number
--- @param datasource Datasource
--- @return number|nil client_id
--- @return string|nil err
local function start_client(bufnr, datasource)
  local path, path_err = require("abcql.backend").command_path("lsp")
  if not path then
    return nil, path_err
  end
  local handover, handover_err = LSP.write_handover(datasource)
  if not handover then
    return nil, handover_err
  end

  local name = datasource.name
  local adapter = datasource.adapter
  local client_id = vim.lsp.start({
    name = LSP.CLIENT_NAME,
    cmd = { path, "lsp" },
    cmd_env = { [LSP.CONNECTION_FILE_ENV] = handover },
    init_options = {
      datasource = name,
      engine = adapter.ENGINE or "mysql",
      database = adapter.config and adapter.config.database or nil,
      lint_dangerous = require("abcql.db.query").lint_dangerous_enabled(datasource),
    },
    settings = { datasource = name },
    commands = build_commands(datasource),
    handlers = {
      ["abcql/schemaLoaded"] = function(_, result)
        on_schema_loaded(name, result)
      end,
    },
    on_exit = function(_, _, id)
      os.remove(handover)
      if clients[name] == id then
        clients[name] = nil
      end
    end,
  }, {
    bufnr = bufnr,
    reuse_client = function(client, config)
      return client.name == config.name and client.settings and client.settings.datasource == config.settings.datasource
    end,
  })

  if not client_id then
    os.remove(handover)
    return nil, "Failed to start the language server"
  end
  -- An existing client was reused: its server never reads this file
  local client = vim.lsp.get_client_by_id(client_id)
  if not (client and client.config.cmd_env and client.config.cmd_env[LSP.CONNECTION_FILE_ENV] == handover) then
    os.remove(handover)
  else
    vim.notify("abcql: loading schema for " .. name .. "…", vim.log.levels.INFO)
  end
  return client_id, nil
end

--- Start (or reuse) the language server of a datasource and attach the buffer
---@param bufnr number Buffer number
---@param datasource Datasource Datasource to use
---@param callback fun(err: string|nil) Called once the buffer is attached, or with the error
function LSP.start(bufnr, datasource, callback)
  -- Detach from a previous datasource's client, if any
  if buffers[bufnr] and buffers[bufnr] ~= datasource.name then
    LSP.stop(bufnr)
  end
  if not vim.api.nvim_buf_is_valid(bufnr) then
    callback("buffer is no longer valid")
    return
  end

  local client = live_client(datasource.name)
  local client_id, err
  if client then
    client_id = client.id
    if not vim.lsp.buf_attach_client(bufnr, client_id) then
      err = "Failed to attach the buffer to the language server"
    end
  else
    client_id, err = start_client(bufnr, datasource)
  end
  if err then
    callback(err)
    return
  end

  clients[datasource.name] = client_id
  buffers[bufnr] = datasource.name

  -- Clean up when buffer is deleted to prevent stale entries
  vim.api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, {
    buffer = bufnr,
    once = true,
    callback = function()
      LSP.stop(bufnr)
    end,
  })

  callback(nil)
end

--- Detach a buffer from its datasource client; the client stops when no buffer uses it
---@param bufnr number Buffer number
function LSP.stop(bufnr)
  local datasource_name = buffers[bufnr]
  if not datasource_name then
    return
  end
  buffers[bufnr] = nil

  local client = live_client(datasource_name)
  if not client then
    return
  end
  if vim.api.nvim_buf_is_valid(bufnr) and vim.lsp.buf_is_attached(bufnr, client.id) then
    vim.lsp.buf_detach_client(bufnr, client.id)
  end

  for other, name in pairs(buffers) do
    if name == datasource_name and vim.api.nvim_buf_is_valid(other) then
      return
    end
  end
  client:stop()
  clients[datasource_name] = nil
end

--- Send a request to a datasource's language server
--- @param datasource_name string
--- @param method string
--- @param params table|nil
--- @param callback fun(err: string|nil, result: any)
function LSP.request(datasource_name, method, params, callback)
  local client = live_client(datasource_name)
  if not client then
    callback("no language server is running for " .. datasource_name, nil)
    return
  end
  local attached = nil
  for bufnr, name in pairs(buffers) do
    if name == datasource_name and vim.api.nvim_buf_is_valid(bufnr) then
      attached = bufnr
      break
    end
  end
  local ok = client:request(method, params, function(err, result)
    if err then
      callback(type(err) == "table" and err.message or tostring(err), nil)
      return
    end
    callback(nil, result)
  end, attached)
  if not ok then
    callback("the language server of " .. datasource_name .. " is not running", nil)
  end
end

--- Reload a datasource's schema cache in its language server, which republishes diagnostics.
--- A failed load is reported by the server's `abcql/schemaLoaded` notification.
---@param datasource_name string
---@param callback fun(err: string|nil) Called when the reload is done
function LSP.refresh_schema(datasource_name, callback)
  vim.notify("abcql: refreshing schema for " .. datasource_name .. "…", vim.log.levels.INFO)
  LSP.request(datasource_name, "abcql/refreshSchema", nil, function(err, result)
    if err then
      callback(err)
    elseif type(result) == "table" and result.status ~= "loaded" then
      callback(result.error ~= vim.NIL and result.error or "schema not loaded")
    else
      callback(nil)
    end
  end)
end

--- State of a datasource's schema cache: "loaded", "loading" or "error" (`nil` and the error
--- when no server runs for it)
---@param datasource_name string
---@param callback fun(status: { status: string, error: string|nil }|nil, err: string|nil)
function LSP.schema_status(datasource_name, callback)
  LSP.request(datasource_name, "abcql/schemaStatus", nil, function(err, result)
    callback(result, err)
  end)
end

--- Check if LSP is running for a buffer
---@param bufnr number Buffer number
---@return boolean True if LSP is running
function LSP.is_running(bufnr)
  local name = buffers[bufnr]
  return name ~= nil and live_client(name) ~= nil
end

--- Get the datasource name for a buffer's LSP
---@param bufnr number Buffer number
---@return string|nil Datasource name, or nil if not running
function LSP.get_datasource_name(bufnr)
  return buffers[bufnr]
end

--- Client id for a datasource (nil when not started)
---@param datasource_name string
---@return number|nil
function LSP.get_client_id(datasource_name)
  local client = live_client(datasource_name)
  return client and client.id or nil
end

return LSP
