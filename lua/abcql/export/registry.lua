--- The export formats `abcql-backend export` offers (`{"op": "list"}`), loaded once per session:
--- the formatters themselves live in the backend (backend/internal/export).
---@class abcql.export.Registry
local Registry = {}

---@class abcql.export.Format
---@field name string
---@field description string Short description shown in the format picker
---@field extension string File extension of an export
---@field charwise boolean Pastes inline

--- How long (ms) the format list may take
Registry.TIMEOUT_MS = 5000

---@type { names: string[], by_name: table<string, abcql.export.Format> }|nil
local cache = nil

--- Load the format list from the backend (a failure is not cached, so a later build is picked up)
--- @return { names: string[], by_name: table<string, abcql.export.Format> }|nil
--- @return string|nil err
local function load()
  if cache then
    return cache, nil
  end
  local formats, err = require("abcql.backend").call_sync("export", { op = "list" }, Registry.TIMEOUT_MS)
  if type(formats) ~= "table" then
    return nil, err or "abcql-backend returned no export formats"
  end
  local loaded = { names = {}, by_name = {} }
  for _, format in ipairs(formats) do
    table.insert(loaded.names, format.name)
    loaded.by_name[format.name] = format
  end
  table.sort(loaded.names)
  cache = loaded
  return cache, nil
end

--- A format by name, or nil (with the error when the list couldn't be loaded)
--- @param name string
--- @return abcql.export.Format|nil
--- @return string|nil err
function Registry.get(name)
  local loaded, err = load()
  if not loaded then
    return nil, err
  end
  return loaded.by_name[name], nil
end

--- Short description of a format
--- @param name string
--- @return string|nil
function Registry.description(name)
  local format = Registry.get(name)
  return format and format.description or nil
end

--- Format names, sorted (empty, with the error, when the list couldn't be loaded)
--- @return string[]
--- @return string|nil err
function Registry.list()
  local loaded, err = load()
  if not loaded then
    return {}, err
  end
  return vim.list_slice(loaded.names), nil
end

--- Forget the loaded list (tests)
function Registry.clear()
  cache = nil
end

return Registry
