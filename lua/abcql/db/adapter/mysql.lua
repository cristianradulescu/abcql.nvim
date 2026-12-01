local Adapter = require("abcql.db.adapter.base")
local Query = require("abcql.db.query")

---@class abcql.db.adapter.MySQLAdapter: abcql.db.adapter.Adapter
local MySQLAdapter = {}
MySQLAdapter.__index = MySQLAdapter
setmetatable(MySQLAdapter, { __index = Adapter })

--- Engine identifier sent to abcql-backend
MySQLAdapter.ENGINE = "mysql"

--- Create a new MySQL adapter instance
--- @param config AdapterConfig Configuration parameters for the adapter
--- @return table The adapter instance
function MySQLAdapter.new(config)
  local self = Adapter.new(config)
  return setmetatable(self, MySQLAdapter)
end

--- Execute a query with possible asynchronous callback
--- @param query string The SQL query to execute
--- @param opts table|nil Optional parameters (adapter-specific)
--- @param callback function Called with (results, error) where results is structured data
function MySQLAdapter:execute_query(query, opts, callback)
  if callback == nil then
    return Query.execute_sync(self, query, opts)
  end

  return Query.execute_async(self, query, callback, opts)
end

--- Escape a MySQL identifier using backticks
--- @param name string The identifier to escape
--- @return string The escaped identifier with backticks
function MySQLAdapter:escape_identifier(name)
  return "`" .. name:gsub("`", "``") .. "`"
end

--- Escape a value for MySQL queries by escaping single quotes
--- @param value string The value to escape
--- @return string The escaped value
function MySQLAdapter:escape_value(value)
  return value:gsub("'", "''")
end

return MySQLAdapter
