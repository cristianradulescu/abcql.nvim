---@class abcql.Backend
local M = {}

--- Resolve the path to the abcql-backend binary.
--- Checks the user-configured `backend.path` override first, then falls back
--- to `bin/abcql-backend` relative to the plugin's own runtime directory.
--- @return string|nil path
function M.get_path()
  local ok, config = pcall(require, "abcql.config")
  local configured = ok and config.backend and config.backend.path
  if configured and configured ~= "" then
    return configured
  end

  local found = vim.api.nvim_get_runtime_file("bin/abcql-backend", false)
  return found[1]
end

--- @param path string|nil
--- @return string
local function missing_binary_error(path)
  local suffix = "Run `make build` in the abcql.nvim plugin directory, "
    .. 'or add build = "make build" to your plugin manager spec.'

  if path then
    return "abcql-backend not found or not executable at: " .. path .. ". " .. suffix
  end
  return "abcql-backend binary not found. " .. suffix
end

--- Path of the backend binary, or the error explaining that it is missing.
--- @return string|nil path
--- @return string|nil err
function M.executable_path()
  local path = M.get_path()
  if not path or vim.fn.executable(path) ~= 1 then
    return nil, missing_binary_error(path)
  end
  return path, nil
end

--- Parse a vim.system() completion result into (response, err).
--- @param result vim.SystemCompleted
--- @return table|nil response
--- @return string|nil err
local function parse_result(result)
  local ok, decoded = pcall(vim.json.decode, result.stdout or "")

  if ok and type(decoded) == "table" then
    -- A batch that failed part-way still carries the results before the
    -- failure (`results`) and which statement failed (`failed_index`, 0-based),
    -- so it is returned whole, with its `error` set, rather than as an error.
    if decoded.error and decoded.error ~= "" and decoded.failed_index == nil then
      return nil, decoded.error
    end
    return decoded, nil
  end

  local err = result.stderr
  if not err or err == "" then
    err = "abcql-backend exited with code " .. tostring(result.code)
  end
  return nil, err
end

--- Default timeout (ms) passed to vim.system, kept comfortably above the
--- request's own timeout_ms (applied to getting a connection and to each statement of a batch) so the backend
--- gets a chance to report its own timeout error before the process is killed
--- outright.
--- @param request table
--- @return number
local function process_timeout(request)
  return (request.timeout_ms or 30000) * (#(request.statements or {}) + 1) + 5000
end

--- The commands a binary that predates `version --json` (1.0.0) has.
local LEGACY_COMMANDS = { exec = true, serve = true, version = true }

--- Cached result of the version handshake: `{ version, commands }` or `{ err }`. It lives for the
--- Neovim session (`:AbcqlDatasourceReload` keeps it): a rebuilt binary needs a restart.
--- @type { version: string|nil, commands: table<string, boolean>|nil, err: string|nil }|nil
local compat = nil

local REBUILD_HINT = 'run "make build" in the plugin directory'

--- Run `version --json` and compare it with the plugin version.
--- @param path string
--- @return { version: string|nil, commands: table<string, boolean>|nil, err: string|nil }
local function check_compat(path)
  local ok_run, result = pcall(function()
    return vim.system({ path, "version", "--json" }, { text = true, timeout = 5000 }):wait()
  end)
  if not ok_run then
    return { err = "abcql-backend version check failed: " .. tostring(result) }
  end

  local stdout = vim.trim(result.stdout or "")
  local backend_version, commands
  local ok_json, decoded = pcall(vim.json.decode, stdout)
  if ok_json and type(decoded) == "table" and type(decoded.version) == "string" then
    backend_version = decoded.version
    commands = {}
    for _, name in ipairs(type(decoded.commands) == "table" and decoded.commands or {}) do
      commands[name] = true
    end
  else
    -- A binary from before `version --json` ignores the flag and prints the plain line.
    backend_version = result.code == 0 and stdout:match("^abcql%-backend%s+(%S+)$") or nil
    commands = LEGACY_COMMANDS
  end

  if not backend_version then
    local detail = vim.trim(result.stderr or "")
    if detail == "" then
      detail = "exited with code " .. tostring(result.code)
    end
    return { err = string.format("abcql-backend version check failed (%s): %s", detail, REBUILD_HINT) }
  end

  local plugin_version = require("abcql.version")
  if backend_version == "dev" then
    vim.schedule(function()
      vim.notify(
        "abcql-backend is a dev build (plain `go build`): not checking it against abcql.nvim " .. plugin_version,
        vim.log.levels.INFO
      )
    end)
  elseif backend_version ~= plugin_version then
    return {
      err = string.format("abcql-backend is %s, abcql.nvim is %s: %s", backend_version, plugin_version, REBUILD_HINT),
    }
  end
  return { version = backend_version, commands = commands }
end

--- Check, once per Neovim session, that the backend binary comes from the same release as the
--- plugin (a `dev` build is accepted) and, when `command` is given, that it has that command.
--- A missing binary is not cached, so building it later works without a restart.
--- @param command string|nil
--- @return boolean ok
--- @return string|nil err
function M.ensure_compatible(command)
  if not compat then
    local path, path_err = M.executable_path()
    if not path then
      return false, path_err
    end
    compat = check_compat(path)
  end

  if compat.err then
    return false, compat.err
  end
  if command and not compat.commands[command] then
    return false,
      string.format(
        'abcql-backend %s has no "%s" command, abcql.nvim is %s: %s',
        compat.version,
        command,
        require("abcql.version"),
        REBUILD_HINT
      )
  end
  return true, nil
end

--- Path of a backend binary that is compatible with the plugin and has `command`, or the error.
--- @param command string
--- @return string|nil path
--- @return string|nil err
function M.command_path(command)
  local path, path_err = M.executable_path()
  if not path then
    return nil, path_err
  end
  local ok, err = M.ensure_compatible(command)
  if not ok then
    return nil, err
  end
  return path, nil
end

--- Run a one-shot backend command asynchronously: `request` is written to its stdin as JSON and
--- the single JSON object it prints is decoded. A response carrying `error` (other than a
--- partially failed batch, see `parse_result`) is reported as the error.
--- Returns the vim.system handle so callers can cancel with `handle:kill()`; a killed process
--- reports the error "Query cancelled".
--- @param command string Backend subcommand, e.g. "exec"
--- @param request table
--- @param callback fun(response: table|nil, err: string|nil)
--- @param timeout_ms number|false|nil Process timeout; nil derives one from `request.timeout_ms`, false
--- sets none (for a command that bounds each of its steps itself)
--- @return vim.SystemObj|nil handle
function M.call(command, request, callback, timeout_ms)
  local path, path_err = M.command_path(command)
  if not path then
    callback(nil, path_err)
    return nil
  end

  local ok, body = pcall(vim.json.encode, request)
  if not ok then
    callback(nil, "Failed to encode backend request: " .. tostring(body))
    return nil
  end

  local timeout = timeout_ms
  if timeout == nil then
    timeout = process_timeout(request)
  end
  return vim.system({ path, command }, {
    stdin = body,
    text = true,
    timeout = timeout or nil,
  }, function(result)
    vim.schedule(function()
      if result.signal and result.signal ~= 0 and (result.stdout == nil or result.stdout == "") then
        callback(nil, "Query cancelled")
        return
      end
      callback(parse_result(result))
    end)
  end)
end

--- Run a one-shot backend command synchronously (blocking). Same contract as `call`.
--- @param command string
--- @param request table
--- @param timeout_ms number|nil Process timeout; defaults to one derived from `request.timeout_ms`
--- @return table|nil response
--- @return string|nil err
function M.call_sync(command, request, timeout_ms)
  local path, path_err = M.command_path(command)
  if not path then
    return nil, path_err
  end

  local ok, body = pcall(vim.json.encode, request)
  if not ok then
    return nil, "Failed to encode backend request: " .. tostring(body)
  end

  local result = vim
    .system({ path, command }, {
      stdin = body,
      text = true,
      timeout = timeout_ms or process_timeout(request),
    })
    :wait()

  return parse_result(result)
end

--- Invoke `abcql-backend exec` asynchronously with a JSON request.
--- @param request table Request matching the Go backend's protocol (see backend/protocol.go)
--- @param callback fun(response: table|nil, err: string|nil)
--- @return vim.SystemObj|nil handle
function M.invoke(request, callback)
  return M.call("exec", request, callback)
end

--- Invoke `abcql-backend exec` synchronously (blocking) with a JSON request.
--- @param request table Request matching the Go backend's protocol
--- @return table|nil response
--- @return string|nil err
function M.invoke_sync(request)
  return M.call_sync("exec", request)
end

return M
