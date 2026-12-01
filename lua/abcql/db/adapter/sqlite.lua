local Adapter = require("abcql.db.adapter.base")
local Query = require("abcql.db.query")

---@class abcql.db.adapter.SQLiteAdapter: abcql.db.adapter.Adapter
local SQLiteAdapter = {}
SQLiteAdapter.__index = SQLiteAdapter
setmetatable(SQLiteAdapter, { __index = Adapter })

--- Engine identifier sent to abcql-backend
SQLiteAdapter.ENGINE = "sqlite"

--- Create a new SQLite adapter instance
--- @param config AdapterConfig Configuration parameters for the adapter (`path` is the database file)
--- @return table The adapter instance
function SQLiteAdapter.new(config)
  local self = Adapter.new(config)
  return setmetatable(self, SQLiteAdapter)
end

--- The backend opens `path`; `database` is the schema name ("main") the rest of the
--- plugin qualifies tables with, so it isn't sent.
--- @param query string The SQL query to execute
--- @param opts table|nil Optional parameters (timeout?: number in ms, max_rows?: number)
--- @return table|nil request
--- @return string|nil err
function SQLiteAdapter:build_backend_request(query, opts)
  local request, err = Adapter.build_backend_request(self, query, opts)
  if not request then
    return nil, err
  end
  request.database = self.config.path
  return request, nil
end

--- A database file has no password: a configured keyring secret is never looked up.
--- @return nil
--- @return nil
function SQLiteAdapter:resolve_password()
  return nil, nil
end

--- Execute a query with possible asynchronous callback
--- @param query string The SQL query to execute
--- @param opts table|nil Optional parameters (adapter-specific)
--- @param callback function Called with (results, error) where results is structured data
function SQLiteAdapter:execute_query(query, opts, callback)
  if callback == nil then
    return Query.execute_sync(self, query, opts)
  end

  return Query.execute_async(self, query, callback, opts)
end

--- Escape a SQLite identifier using double quotes
--- @param name string The identifier to escape
--- @return string The escaped identifier with double quotes
function SQLiteAdapter:escape_identifier(name)
  return '"' .. name:gsub('"', '""') .. '"'
end

--- Escape a value for SQLite queries by doubling single quotes
--- @param value string The value to escape
--- @return string The escaped value
function SQLiteAdapter:escape_value(value)
  return (value:gsub("'", "''"))
end

return SQLiteAdapter
