--- Auto-LIMIT configuration: the LIMIT `abcql-backend analyze` adds to a plain top-level SELECT
--- before it is sent (see backend/internal/sqltext), so the server limits the result instead of
--- the backend's `max_rows` cap.
---@class abcql.db.Limit
local M = {}

--- The auto-LIMIT for a datasource: its `auto_limit` flag, else
--- `query.auto_limit`, else `query.max_rows`, else 1000.
--- @param datasource Datasource|nil
--- @return number limit 0 when disabled
function M.for_datasource(datasource)
  local limit = datasource and datasource.auto_limit
  if limit == nil then
    local ok, config = pcall(require, "abcql.config")
    local query = ok and type(config.query) == "table" and config.query or {}
    limit = query.auto_limit
    if limit == nil then
      limit = query.max_rows
    end
    if limit == nil then
      limit = 1000
    end
  end
  if type(limit) ~= "number" or limit <= 0 then
    return 0
  end
  return math.floor(limit)
end

return M
