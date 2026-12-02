--- Storage module for query history persistence
--- Handles file I/O operations for saving and loading history entries
---@class abcql.history.Storage
---
--- An entry is two files: `<id>.json` (query, datasource, error, the result without its rows) and
--- `rows/<id>.json` (the result rows, every one of them), so a picker can list entries without
--- decoding their rows. An entry without result rows (an error, rows kept out of history) is only
--- `<id>.json`.
local Storage = {}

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

--- Get the directory holding the entries' rows files
---@return string
function Storage.get_rows_dir()
  return Storage.get_history_dir() .. "/rows"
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

--- Get the file path of a history entry's result rows
---@param id string The entry ID
---@return string path The full file path
function Storage.get_rows_path(id)
  return Storage.get_rows_dir() .. "/" .. id .. ".json"
end

--- Encode a Lua table to JSON string. vim.json (lua-cjson) is several times faster than
--- vim.fn.json_encode on a large result, and its output decodes to the same table (empty tables
--- are `[]`, `/` isn't escaped).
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

--- Split an entry for disk: the entry with `result.rows` left out and `result.rows_file = true`, and
--- the rows on their own. The entry itself is not modified. An entry without result rows stays
--- whole.
---@param entry table
---@return table meta
---@return table|nil rows
local function split(entry)
  local result = entry.result
  if type(result) ~= "table" or type(result.rows) ~= "table" or result.rows_omitted then
    return entry, nil
  end
  local meta_result = {}
  for key, value in pairs(result) do
    meta_result[key] = value
  end
  meta_result.rows = nil
  meta_result.rows_file = true
  local meta = {}
  for key, value in pairs(entry) do
    meta[key] = value
  end
  meta.result = meta_result
  return meta, result.rows
end

--- Prepare an entry for disk: make sure the directory exists, split off its rows and encode both.
---@param entry table
---@return string|nil meta_json
---@return string|nil rows_json Nil when the entry has no rows file
---@return string|nil error
local function prepare(entry)
  local ok, err = Storage.ensure_dir()
  if not ok then
    return nil, nil, err
  end
  local meta, rows = split(entry)
  local rows_json
  if rows then
    ok, err = require("abcql.fs").ensure_private_dir(Storage.get_rows_dir())
    if not ok then
      return nil, nil, "Failed to create history directory: " .. tostring(err)
    end
    rows_json, err = encode_json(rows)
    if not rows_json then
      return nil, nil, err
    end
  end
  local meta_json
  meta_json, err = encode_json(meta)
  if not meta_json then
    return nil, nil, err
  end
  return meta_json, rows_json, nil
end

--- Write a history entry to disk (the rows file first, so a listed entry has its rows)
---@param entry table The history entry to save
---@return boolean success True if saved successfully
---@return string|nil error Error message if failed
function Storage.write_entry(entry)
  local meta_json, rows_json, err = prepare(entry)
  if not meta_json then
    return false, err
  end

  local fs = require("abcql.fs")
  -- 0600 whatever the umask
  if rows_json then
    local written, write_err = fs.write_private(Storage.get_rows_path(entry.id), rows_json)
    if not written then
      return false, write_err
    end
  end
  local written, write_err = fs.write_private(Storage.get_entry_path(entry.id), meta_json)
  if not written then
    os.remove(Storage.get_rows_path(entry.id))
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
--- by libuv's thread pool (`abcql.fs.write_private_async`), the rows file first. Until both files
--- are written the entry is served from memory. Pending writes are flushed before Neovim exits.
---@param entry table The history entry to save
---@param callback? fun(ok: boolean, err: string|nil) Called on the main loop once the write ends
---@return boolean ok False when the entry couldn't be prepared (nothing is written then)
---@return string|nil error
function Storage.write_entry_async(entry, callback)
  local meta_json, rows_json, err = prepare(entry)
  if not meta_json then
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

  local fs = require("abcql.fs")
  local function done(ok, write_err)
    if not ok then
      os.remove(Storage.get_rows_path(entry.id))
    end
    pending[entry.id] = nil
    if callback then
      callback(ok, write_err)
    end
  end
  local function write_meta()
    fs.write_private_async(Storage.get_entry_path(entry.id), meta_json, done)
  end

  pending[entry.id] = entry
  if rows_json then
    fs.write_private_async(Storage.get_rows_path(entry.id), rows_json, function(ok, write_err)
      if not ok then
        done(false, write_err)
        return
      end
      write_meta()
    end)
  else
    write_meta()
  end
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

--- A copy of an entry with its result rows left out
---@param entry table
---@return table
local function without_rows(entry)
  local copy = {}
  for key, value in pairs(entry) do
    copy[key] = value
  end
  if type(entry.result) == "table" then
    local result = {}
    for key, value in pairs(entry.result) do
      result[key] = value
    end
    result.rows = nil
    result.rows_file = nil
    copy.result = result
  end
  return copy
end

--- Read a file whole
---@param path string
---@return string|nil content
---@return string|nil error
local function read_file(path)
  local file, open_err = io.open(path, "r")
  if not file then
    return nil, tostring(open_err)
  end
  local content = file:read("*a")
  file:close()
  return content, nil
end

--- Read a history entry from disk
---@param id string The entry ID to load
---@param opts? { rows: boolean? } `rows = false` leaves `result.rows` out and doesn't read the
---  rows file (what a picker needs: query, datasource, error, counts)
---@return table|nil entry The loaded entry, or nil on error
---@return string|nil error Error message if failed
function Storage.read_entry(id, opts)
  local want_rows = not (opts and opts.rows == false)
  if pending[id] then
    if not want_rows then
      return without_rows(pending[id]), nil
    end
    return vim.deepcopy(pending[id]), nil
  end

  local content, open_err = read_file(Storage.get_entry_path(id))
  if not content then
    return nil, "Failed to open history file: " .. open_err
  end
  if content == "" then
    return nil, "Empty history file"
  end

  local entry, decode_err = decode_json(content)
  if not entry then
    return nil, decode_err
  end
  if type(entry) ~= "table" then
    return entry, nil
  end
  if not want_rows then
    return without_rows(entry), nil
  end

  local result = entry.result
  if type(result) == "table" and result.rows_file then
    local rows_content, rows_err = read_file(Storage.get_rows_path(id))
    if not rows_content then
      return nil, "Failed to open history rows file: " .. rows_err
    end
    -- vim.json: about three times faster than vim.fn.json_decode on a large result, and the same
    -- table for rows (arrays of strings and nulls, null as vim.NIL)
    local ok, rows = pcall(vim.json.decode, rows_content)
    if not ok or type(rows) ~= "table" then
      return nil, "JSON decoding failed: " .. tostring(rows)
    end
    result.rows = rows
    result.rows_file = nil
  end
  -- Entries written before typed NULLs hold "NULL" text for SQL NULL
  require("abcql.db.nulls").ensure(result)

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
    local id = type == "file" and name:match("^(.+)%.json$")
    if id and not seen[id] then
      table.insert(entries, id)
    end
  end

  -- Sort by ID (which is timestamp-based) in descending order (newest first)
  table.sort(entries, function(a, b)
    return a > b
  end)

  return entries
end

--- Delete a history entry (and its rows file)
---@param id string The entry ID to delete
---@return boolean success True if deleted successfully
---@return string|nil error Error message if failed
function Storage.delete_entry(id)
  local path = Storage.get_entry_path(id)
  local ok, err = os.remove(path)
  -- an entry without result rows has no rows file
  os.remove(Storage.get_rows_path(id))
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

  -- also a rows file left without its entry (Neovim stopped between the two writes)
  vim.fn.delete(Storage.get_rows_dir(), "rf")

  return deleted
end

return Storage
