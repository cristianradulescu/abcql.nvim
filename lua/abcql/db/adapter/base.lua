---@alias AdapterConfig { host?: string, port?: number, user?: string, password?: string, secret?: abcql.SecretRef, database?: string, path?: string, options?: table<string, string>, proxy?: string }

--- An engine adapter: which engine a datasource uses and how to build its connection request.
--- Engine knowledge (introspection SQL, quoting) lives in the backend (backend/internal/dialect);
--- `escape_identifier`/`escape_value` stay here only until their last callers (the exports) move (M4).
---@class abcql.db.adapter.Adapter
---@field config {}
---@field ENGINE string|nil Engine identifier sent to abcql-backend (e.g. "mysql"); defaults to "mysql" if unset
---@field escape_identifier fun(self: abcql.db.adapter.Adapter, name: string): string
---@field escape_value fun(self: abcql.db.adapter.Adapter, value: string): string
local Adapter = {}
Adapter.__index = Adapter

--- Create a new adapter instance
--- @param config AdapterConfig Configuration parameters for the adapter
--- @return abcql.db.adapter.Adapter
function Adapter.new(config)
  local self = setmetatable({}, Adapter)
  self.config = config or {}
  return self
end

--- Execute a query with possible asynchronous callback
--- @param query string The SQL query to execute
--- @param opts table|nil Optional parameters (adapter-specific)
--- @param callback function Called with (results, error) where results is structured data
function Adapter:execute_query(query, opts, callback)
  error("execute_query must be implemented by adapter")
end

--- Escape a database identifier (table name, column name, etc.)
--- @param name string The identifier to escape
--- @return string The escaped identifier
function Adapter:escape_identifier(name)
  return name
end

--- Escape a value for use in SQL queries
--- @param value string The value to escape
--- @return string The escaped value
function Adapter:escape_value(value)
  return value
end

--- Parse a SOCKS proxy URL into components
--- @param proxy_url string Proxy URL (e.g., "socks5://localhost:1080")
--- @return table|nil Parsed proxy with type, host, port fields
--- @return string|nil Error message if parsing failed
local function parse_proxy_url(proxy_url)
  local proxy_type, host, port = proxy_url:match("^(socks[45])://([^:]+):(%d+)$")
  if not proxy_type then
    return nil,
      "Invalid proxy URL format: "
        .. require("abcql.db.connection.dsn").mask(proxy_url)
        .. " (expected socks4://host:port or socks5://host:port)"
  end
  return { type = proxy_type, host = host, port = tonumber(port) }, nil
end

--- The connection password: the DSN's, or -- with a keyring `secret` -- looked
--- up the first time a request is built and then kept on this adapter for the
--- rest of the session. A datasource reload creates fresh adapters, which look
--- it up again. A failed lookup is not kept, so the next query retries.
--- @return string|nil password
--- @return string|nil err
function Adapter:resolve_password()
  if self.config.password ~= nil or self.config.secret == nil then
    return self.config.password, nil
  end
  local password, err = require("abcql.secret").lookup(self.config.secret)
  if not password then
    return nil, "Failed to resolve keyring secret: " .. tostring(err or "no value returned")
  end
  self.config.password = password
  return password, nil
end

--- Build the JSON-serializable request table sent to abcql-backend for a query.
--- Generic across engines: connection fields come straight from `self.config`
--- (already parsed by abcql.db.connection.registry; a keyring secret is
--- resolved here, on first use), so most adapters shouldn't need to override this.
--- @param query string The SQL query to execute
--- @param opts table|nil Optional parameters (database?: string, timeout?: number in ms, max_rows?: number)
--- @return table|nil request nil when the password could not be resolved
--- @return string|nil err Why there is no request (e.g. the keyring lookup failed)
function Adapter:build_backend_request(query, opts)
  opts = opts or {}

  local password, password_err = self:resolve_password()
  if password_err then
    return nil, password_err
  end

  local timeout = opts.timeout
  local max_rows = opts.max_rows
  local ok, config = pcall(require, "abcql.config")
  if ok and type(config) == "table" then
    if timeout == nil and type(config.backend) == "table" then
      timeout = config.backend.timeout_ms
    end
    if max_rows == nil and type(config.query) == "table" then
      max_rows = config.query.max_rows
    end
  end

  -- vim.json.encode has no way to tell an empty map from an empty array, and
  -- defaults to `[]` for an empty plain Lua table -- which Go's
  -- map[string]string field rejects. vim.empty_dict() forces `{}` instead.
  local options = self.config.options
  if not options or not next(options) then
    options = vim.empty_dict()
  end

  local request = {
    engine = self.ENGINE or "mysql",
    host = self.config.host,
    port = self.config.port,
    user = self.config.user,
    password = password,
    database = opts.database or self.config.database,
    options = options,
    sql = query,
    timeout_ms = timeout,
    max_rows = max_rows,
  }

  if self.config.proxy then
    local proxy, err = parse_proxy_url(self.config.proxy)
    if proxy then
      request.proxy = proxy
    else
      vim.notify("abcql: " .. err, vim.log.levels.ERROR)
    end
  end

  return request, nil
end

---@alias abcql.SchemaOp "databases"|"tables"|"columns"|"constraints"|"indexes"|"snapshot"

--- Introspect the schema through `abcql-backend schema` (see its section in README.md for each op's
--- result): one backend process and connection pool per call, never capped by `query.max_rows`.
--- `databases` gives `{name, system, qualified}[]`; `tables` (target `database`) `{name, type,
--- qualified}[]`; `columns` (`database`, `table`) `{name, type, qualified}[]`; `constraints`
--- `{primary_key, foreign_keys}`; `indexes` `{name, columns, unique}[]`; `snapshot` (optional
--- `databases`) everything the LSP cache holds, with per-database `errors`.
--- @param op abcql.SchemaOp
--- @param target { database?: string, table?: string, databases?: string[] }|nil
--- @param callback fun(result: any, err: string|nil)
--- @return vim.SystemObj|nil handle
function Adapter:schema(op, target, callback)
  local request, err = self:build_backend_request(nil, { max_rows = 0 })
  if not request then
    callback(nil, err)
    return nil
  end
  request.sql = nil
  request.max_rows = nil
  request.op = op
  -- An empty table would encode as `[]`, which the backend can't read as an object
  request.target = (target and next(target)) and target or vim.empty_dict()
  -- The backend bounds every step with timeout_ms, so the process itself gets no deadline
  return require("abcql.backend").call("schema", request, function(response, call_err)
    if not response then
      callback(nil, call_err)
      return
    end
    callback(response.result, nil)
  end, false)
end

return Adapter
