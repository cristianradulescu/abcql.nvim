--- Storage module for query history persistence
--- Handles file I/O operations for saving and loading history entries
---@class abcql.history.Storage
local Storage = {}

local MAX_ROWS_TO_SAVE = 1000 -- Limit rows saved per query to manage disk space

--- Get the history directory path
---@return string The absolute path to the history directory
function Storage.get_history_dir()
  return vim.fn.stdpath("data") .. "/abcql/query_history"
end

--- Ensure the history directory exists and is private (0700, also when an
--- older version created it with looser permissions): entries hold query text
--- and result rows.
---@return boolean success True if directory exists or was created
---@return string|nil error Error message if failed
function Storage.ensure_dir()
  local ok, err = require("abcql.fs").ensure_private_dir(Storage.get_history_dir())
  if not ok then
    return false, "Failed to create history directory: " .. tostring(err)
  end
  return true, nil
end

--- Last id handed out, so ids generated in the same microsecond still increase
local last_id = nil

--- Generate a unique ID for a history entry. Ids sort in creation order (the index lists them
--- newest first by name), also for several entries saved within the same second.
---@return string id Unique identifier: local time plus microseconds, `YYYYMMDD_HHMMSS_uuuuuu`
function Storage.generate_id()
  local sec, usec = vim.uv.gettimeofday()
  local id = os.date("%Y%m%d_%H%M%S", sec) .. "_" .. string.format("%06d", usec)
  if last_id and id <= last_id then
    local prefix, suffix = last_id:match("^(.*_)(%d+)$")
    local bumped = tonumber(suffix) + 1
    if bumped <= 999999 then
      id = prefix .. string.format("%06d", bumped)
    end
  end
  last_id = id
  return id
end

--- Get the file path for a history entry
---@param id string The entry ID
---@return string path The full file path
function Storage.get_entry_path(id)
  return Storage.get_history_dir() .. "/" .. id .. ".json"
end

--- Encode a Lua table to JSON string. vim.json (lua-cjson) is several times faster than
--- vim.fn.json_encode on a 1,000-row result, and its output decodes to the same table (empty
--- tables are `[]`, `/` isn't escaped), so older releases read it as before.
---@param data table The data to encode
---@return string|nil json The JSON string, or nil on error
---@return string|nil error Error message if encoding failed
local function encode_json(data)
  local ok, result = pcall(vim.json.encode, data)
  if not ok then
    return nil, "JSON encoding failed: " .. tostring(result)
  end
  return result, nil
end

--- Decode a JSON string to Lua table
---@param json string The JSON string to decode
---@return table|nil data The decoded data, or nil on error
---@return string|nil error Error message if decoding failed
local function decode_json(json)
  local ok, result = pcall(vim.fn.json_decode, json)
  if not ok then
    return nil, "JSON decoding failed: " .. tostring(result)
  end
  return result, nil
end

--- Truncate result rows if they exceed the maximum
---@param result table The query result
---@return table result The potentially truncated result
local function truncate_rows(result)
  if not result or not result.rows then
    return result
  end

  if #result.rows <= MAX_ROWS_TO_SAVE then
    return result
  end

  -- Create a copy with truncated rows
  local truncated = vim.deepcopy(result)
  truncated.rows = {}
  for i = 1, MAX_ROWS_TO_SAVE do
    truncated.rows[i] = result.rows[i]
  end
  truncated.truncated = true
  truncated.original_row_count = result.row_count

  return truncated
end

--- Prepare an entry for disk: make sure the directory exists, truncate large result sets and
--- encode it.
---@param entry table
---@return string|nil json
---@return string|nil error
local function prepare(entry)
  local ok, err = Storage.ensure_dir()
  if not ok then
    return nil, err
  end
  if entry.result then
    entry.result = truncate_rows(entry.result)
  end
  return encode_json(entry)
end

--- Write a history entry to disk
---@param entry table The history entry to save
---@return boolean success True if saved successfully
---@return string|nil error Error message if failed
function Storage.write_entry(entry)
  local json, err = prepare(entry)
  if not json then
    return false, err
  end

  -- 0600 whatever the umask
  local written, write_err = require("abcql.fs").write_private(Storage.get_entry_path(entry.id), json)
  if not written then
    return false, write_err
  end

  return true, nil
end

--- Entries handed to write_entry_async whose file isn't written yet, by id. read_entry and
--- list_entries see them, so an entry is readable as soon as it is saved.
---@type table<string, table>
local pending = {}

--- Whether a VimLeavePre flush is registered
local flush_on_exit = false

--- Write a history entry without blocking the editor: it is encoded here, then written and fsynced
--- by libuv's thread pool (`abcql.fs.write_private_async`). Until the file is written the entry is
--- served from memory. Pending writes are flushed before Neovim exits.
---@param entry table The history entry to save
---@param callback? fun(ok: boolean, err: string|nil) Called on the main loop once the write ends
---@return boolean ok False when the entry couldn't be prepared (nothing is written then)
---@return string|nil error
function Storage.write_entry_async(entry, callback)
  local json, err = prepare(entry)
  if not json then
    return false, err
  end

  if not flush_on_exit then
    flush_on_exit = true
    vim.api.nvim_create_autocmd("VimLeavePre", {
      group = vim.api.nvim_create_augroup("AbcqlHistoryFlush", { clear = true }),
      callback = function()
        Storage.flush()
      end,
    })
  end

  pending[entry.id] = entry
  require("abcql.fs").write_private_async(Storage.get_entry_path(entry.id), json, function(ok, write_err)
    pending[entry.id] = nil
    if callback then
      callback(ok, write_err)
    end
  end)
  return true, nil
end

--- Wait until every pending write has finished
---@param timeout_ms? number How long to wait at most (default 5000)
---@return boolean done False when writes were still pending at the timeout
function Storage.flush(timeout_ms)
  if next(pending) == nil then
    return true
  end
  return vim.wait(timeout_ms or 5000, function()
    return next(pending) == nil
  end, 5) == true
end

--- Read a history entry from disk
---@param id string The entry ID to load
---@return table|nil entry The loaded entry, or nil on error
---@return string|nil error Error message if failed
function Storage.read_entry(id)
  if pending[id] then
    return vim.deepcopy(pending[id]), nil
  end
  local path = Storage.get_entry_path(id)

  local file, open_err = io.open(path, "r")
  if not file then
    return nil, "Failed to open history file: " .. tostring(open_err)
  end

  local content = file:read("*a")
  file:close()

  if not content or content == "" then
    return nil, "Empty history file"
  end

  local entry, decode_err = decode_json(content)
  if not entry then
    return nil, decode_err
  end
  -- Entries written before typed NULLs hold "NULL" text for SQL NULL
  if type(entry) == "table" then
    require("abcql.db.nulls").ensure(entry.result)
  end

  return entry, nil
end

--- List all history entry IDs sorted by timestamp (newest first)
---@return string[] ids Array of entry IDs
function Storage.list_entries()
  local entries = {}
  local seen = {}
  for id in pairs(pending) do
    table.insert(entries, id)
    seen[id] = true
  end

  local handle = vim.uv.fs_scandir(Storage.get_history_dir())
  while handle do
    local name, type = vim.uv.fs_scandir_next(handle)
    if not name then
      break
    end
    if type == "file" and name:match("%.json$") then
      local id = name:gsub("%.json$", "")
      if not seen[id] then
        table.insert(entries, id)
      end
    end
  end

  -- Sort by ID (which is timestamp-based) in descending order (newest first)
  table.sort(entries, function(a, b)
    return a > b
  end)

  return entries
end

--- Delete a history entry
---@param id string The entry ID to delete
---@return boolean success True if deleted successfully
---@return string|nil error Error message if failed
function Storage.delete_entry(id)
  local path = Storage.get_entry_path(id)
  local ok, err = os.remove(path)
  if not ok then
    return false, "Failed to delete history entry: " .. tostring(err)
  end
  return true, nil
end

--- Prune old entries, keeping only the most recent ones
---@param max_entries number Maximum number of entries to keep
---@return number deleted Number of entries deleted
function Storage.prune(max_entries)
  local entries = Storage.list_entries()
  local deleted = 0

  if #entries <= max_entries then
    return 0
  end

  -- Delete oldest entries (they are at the end since list is sorted newest first)
  for i = max_entries + 1, #entries do
    local ok = Storage.delete_entry(entries[i])
    if ok then
      deleted = deleted + 1
    end
  end

  return deleted
end

--- Clear all history entries
---@return number deleted Number of entries deleted
function Storage.clear_all()
  -- a write still in flight would bring its entry back after the clear
  Storage.flush()
  local entries = Storage.list_entries()
  local deleted = 0

  for _, id in ipairs(entries) do
    local ok = Storage.delete_entry(id)
    if ok then
      deleted = deleted + 1
    end
  end

  return deleted
end

return Storage
