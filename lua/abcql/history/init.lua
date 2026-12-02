--- Query history module for navigating through previously executed queries
---@class abcql.history.History
local History = {}

local Storage = require("abcql.history.storage")

-- Configuration
local MAX_HISTORY_ENTRIES = 100

-- In-memory state
local state = {
  -- Cached list of entry IDs (newest first)
  index = nil,
  -- Current position in history (0 = live/latest result, 1+ = history position)
  position = 0,
  -- Currently loaded entry (cached to avoid re-reading file)
  current_entry = nil,
  -- Entry id of the live result shown at position 0 (see History.set_live); when it is the newest
  -- entry, navigation skips it so the first step back shows an older query
  live_id = nil,
}

--- Refresh the index from disk
---@return string[] index Array of entry IDs
local function refresh_index()
  state.index = Storage.list_entries()
  return state.index
end

--- Get the current index, refreshing if needed
---@return string[] index Array of entry IDs
local function get_index()
  if not state.index then
    refresh_index()
  end
  return state.index
end

--- Whether history entries of a datasource keep the result rows: the datasource's
--- `history_rows` flag overrides `query.history_rows` (default true).
---@param datasource_name string|nil
---@return boolean
function History.rows_enabled(datasource_name)
  -- Only a datasource that is registered can carry the flag, so abcql.db isn't loaded just for this.
  local Database = package.loaded["abcql.db"]
  local registry = type(Database) == "table" and Database.connectionRegistry or nil
  local datasource = registry and datasource_name and registry:get_datasource(datasource_name)
  if datasource and datasource.history_rows ~= nil then
    return datasource.history_rows ~= false
  end
  local ok, config = pcall(require, "abcql.config")
  return not (ok and type(config.query) == "table" and config.query.history_rows == false)
end

--- The result as it is written to history: without its rows when the datasource
--- keeps them out (the query, headers, counts, duration and errors are kept). The
--- live result is not modified.
---@param result table|nil
---@param datasource_name string|nil
---@return table|nil
local function stored_result(result, datasource_name)
  if type(result) ~= "table" or result.rows == nil or History.rows_enabled(datasource_name) then
    return result
  end
  local copy = {}
  for key, value in pairs(result) do
    copy[key] = value
  end
  copy.rows = {}
  copy.rows_omitted = true
  return copy
end

--- Save a query execution to history
---@param query string The SQL query that was executed
---@param datasource_name string Name of the datasource
---@param database string|nil Database name
---@param result table|nil The query result (nil if error)
---@param error string|nil Error message (nil if success)
---@return boolean success False when the entry couldn't be prepared; a failed write is notified later
---@return string|nil id Id of the saved entry
function History.save(query, datasource_name, database, result, error)
  result = stored_result(result, datasource_name)
  local entry = {
    id = Storage.generate_id(),
    timestamp = os.time(),
    query = query,
    datasource = datasource_name,
    database = database,
    result = result,
    error = error,
  }

  -- Encoded here; written and fsynced off the main thread. The entry is readable right away.
  local ok, err = Storage.write_entry_async(entry, function(written, write_err)
    if not written then
      vim.notify("Failed to save query history: " .. tostring(write_err), vim.log.levels.WARN)
      -- the entry was listed while its write was pending: it is gone now
      state.index = nil
      return
    end
    Storage.prune(MAX_HISTORY_ENTRIES)
  end)
  if not ok then
    vim.notify("Failed to save query history: " .. tostring(err), vim.log.levels.WARN)
    return false
  end

  -- Invalidate cached index so it gets refreshed on next access
  state.index = nil

  -- Reset position to latest
  state.position = 0
  state.current_entry = nil

  return true, entry.id
end

--- Wait for history entries still being written (tests, and before reading the files directly)
---@param timeout_ms? number
---@return boolean done
function History.flush(timeout_ms)
  return Storage.flush(timeout_ms)
end

--- Record the live result now on screen (position 0) and go back to it. `id` is its history
--- entry, nil when the result wasn't saved (e.g. a refused statement).
---@param id string|nil
function History.set_live(id)
  state.live_id = id
  state.position = 0
  state.current_entry = nil
end

--- 1 when the newest entry is the live result (already shown at position 0), else 0
---@return number
local function live_offset()
  local index = get_index()
  return (state.live_id ~= nil and index[1] == state.live_id) and 1 or 0
end

--- Get the total number of history entries
---@return number count Number of entries in history
function History.count()
  return #get_index()
end

--- Check if currently viewing the latest (live) result
---@return boolean is_latest True if at position 0 (latest)
function History.is_at_latest()
  return state.position == 0
end

--- Get current position info
---@return number position Current position (0 = latest)
---@return number total Number of entries reachable by going back (the live result's own entry excluded)
function History.get_position()
  return state.position, History.count() - live_offset()
end

--- Load a history entry by position
---@param position number Position in history (1 = most recent saved, 2 = second most recent, etc.)
---@return table|nil entry The history entry, or nil if not found
local function load_at_position(position)
  local index = get_index()
  if position < 1 or position > #index then
    return nil
  end

  local id = index[position]
  local entry, err = Storage.read_entry(id)
  if not entry then
    vim.notify("Failed to load history entry: " .. (err or "unknown error"), vim.log.levels.WARN)
    return nil
  end

  return entry
end

--- Navigate to the previous query in history (older)
---@return table|nil entry The history entry to display, or nil if at end
function History.go_back()
  local index = get_index()
  local offset = live_offset()
  local new_position = state.position + 1

  if new_position + offset > #index then
    vim.notify("No more history", vim.log.levels.INFO)
    return nil
  end

  local entry = load_at_position(new_position + offset)
  if entry then
    state.position = new_position
    state.current_entry = entry
  end

  return entry
end

--- Navigate to the next query in history (newer)
---@return table|nil entry The history entry to display, or nil if at latest
---@return boolean is_latest True if navigated back to latest (live) result
function History.go_forward()
  if state.position <= 0 then
    vim.notify("Already at latest result", vim.log.levels.INFO)
    return nil, true
  end

  local new_position = state.position - 1

  if new_position == 0 then
    -- Back to live result
    state.position = 0
    state.current_entry = nil
    return nil, true
  end

  local entry = load_at_position(new_position + live_offset())
  if entry then
    state.position = new_position
    state.current_entry = entry
  end

  return entry, false
end

--- Get the current history entry (if viewing history)
---@return table|nil entry The current history entry, or nil if at latest
function History.current()
  if state.position == 0 then
    return nil
  end
  return state.current_entry
end

--- Reset to latest (live) result
function History.reset_to_latest()
  state.position = 0
  state.current_entry = nil
end

--- Clear all history
---@return number deleted Number of entries deleted
function History.clear()
  local deleted = Storage.clear_all()
  state.index = nil
  state.position = 0
  state.current_entry = nil
  state.live_id = nil
  return deleted
end

--- Load a full history entry by id
---@param id string
---@return table|nil entry
function History.get_entry(id)
  local entry = Storage.read_entry(id)
  return entry
end

--- Open a picker (vim.ui.select) over recent history entries and act on the choice:
--- re-run, insert into the editor, or show the stored result.
---@param opts? { limit: number?, bufnr: number? }
function History.pick(opts)
  opts = opts or {}
  local entries = History.get_recent(opts.limit or 50)
  if #entries == 0 then
    vim.notify("abcql: no query history", vim.log.levels.INFO)
    return
  end

  vim.ui.select(entries, {
    prompt = "Query history:",
    format_item = function(entry)
      return string.format(
        "%s %s  %-12s  %s",
        entry.success and "✓" or "✖",
        os.date("%Y-%m-%d %H:%M", entry.timestamp),
        entry.datasource or "",
        entry.query_preview
      )
    end,
  }, function(choice)
    if not choice then
      return
    end
    local entry = History.get_entry(choice.id)
    if not entry then
      vim.notify("abcql: history entry is gone", vim.log.levels.WARN)
      return
    end

    local actions = { "Re-run", "Insert into editor", "Show stored result" }
    vim.ui.select(actions, { prompt = choice.query_preview }, function(action)
      if action == "Re-run" then
        History.rerun(entry, opts.bufnr)
      elseif action == "Insert into editor" then
        History.insert_into_editor(entry, opts.bufnr)
      elseif action == "Show stored result" then
        local UI = require("abcql.ui")
        local display_opts = {
          query = entry.query,
          history_position = "history " .. os.date("%Y-%m-%d %H:%M", entry.timestamp),
          executed_at = entry.timestamp,
          datasource = { name = entry.datasource, adapter = { config = { database = entry.database } } },
        }
        UI.display(entry.error or entry.result, nil, display_opts)
      end
    end)
  end)
end

--- Re-run a history entry against its original datasource (falling back to
--- the buffer's datasource when that one no longer exists)
---@param entry table
---@param bufnr number|nil
function History.rerun(entry, bufnr)
  local Database = require("abcql.db")
  local Query = require("abcql.db.query")
  local datasource = entry.datasource and Database.connectionRegistry:get_datasource(entry.datasource)
  if datasource then
    Query.run(entry.query, datasource, { bufnr = bufnr or vim.api.nvim_get_current_buf() })
    return
  end
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  Database.ensure_datasource(bufnr, function(ds)
    if ds then
      Query.run(entry.query, ds, { bufnr = bufnr })
    end
  end)
end

--- Insert a history entry's query below the cursor of the given (or current) buffer
---@param entry table
---@param bufnr number|nil
function History.insert_into_editor(entry, bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) or not vim.bo[bufnr].modifiable then
    vim.notify("abcql: current buffer is not editable", vim.log.levels.WARN)
    return
  end
  local win = vim.fn.bufwinid(bufnr)
  local row = win ~= -1 and vim.api.nvim_win_get_cursor(win)[1] or vim.api.nvim_buf_line_count(bufnr)
  local lines = vim.split(entry.query, "\n")
  lines[#lines] = lines[#lines] .. ";"
  vim.api.nvim_buf_set_lines(bufnr, row, row, false, lines)
  if win ~= -1 then
    vim.api.nvim_win_set_cursor(win, { row + 1, 0 })
  end
end

--- Get a preview of recent history entries (for potential picker UI)
---@param limit number|nil Maximum number of entries to return (default 20)
---@return table[] entries Array of {id, timestamp, query_preview, datasource}
function History.get_recent(limit)
  limit = limit or 20
  local index = get_index()
  local entries = {}

  for i = 1, math.min(limit, #index) do
    local entry = load_at_position(i)
    if entry then
      local query_preview = entry.query:gsub("\n", " "):sub(1, 50)
      if #entry.query > 50 then
        query_preview = query_preview .. "..."
      end
      table.insert(entries, {
        id = entry.id,
        timestamp = entry.timestamp,
        query_preview = query_preview,
        datasource = entry.datasource,
        success = entry.error == nil,
      })
    end
  end

  return entries
end

return History
