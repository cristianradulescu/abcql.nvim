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

--- Ids reachable by navigation, newest first: the index without the live result's own entry
--- (already shown at position 0), wherever it is (a batch shows one of its statements, not
--- necessarily the newest)
---@return string[]
local function nav_index()
  local index = get_index()
  if state.live_id == nil then
    return index
  end
  return vim.tbl_filter(function(id)
    return id ~= state.live_id
  end, index)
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
  return state.position, #nav_index()
end

--- Load a history entry by position
---@param position number Position in navigation (1 = most recent saved besides the live one, etc.)
---@param opts? { rows: boolean? } Passed to Storage.read_entry (`rows = false`: no result rows)
---@return table|nil entry The history entry, or nil if not found
local function load_at_position(position, opts)
  local index = nav_index()
  if position < 1 or position > #index then
    return nil
  end

  local id = index[position]
  local entry, err = Storage.read_entry(id, opts)
  if not entry then
    vim.notify("Failed to load history entry: " .. (err or "unknown error"), vim.log.levels.WARN)
    return nil
  end

  return entry
end

--- Navigate to the previous query in history (older)
---@return table|nil entry The history entry to display, or nil if at end
function History.go_back()
  local new_position = state.position + 1

  if new_position > #nav_index() then
    vim.notify("No more history", vim.log.levels.INFO)
    return nil
  end

  local entry = load_at_position(new_position)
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

  local entry = load_at_position(new_position)
  if entry then
    state.position = new_position
    state.current_entry = entry
  end

  return entry, false
end

--- Navigate to the entry with this id (the Output log's <CR>), so <C-o>/<C-i> continue from it
---@param id string
---@return table|nil entry The entry to display, nil when it is the live result or is gone
---@return boolean is_latest True when `id` is the live result (position 0)
function History.go_to(id)
  if id == state.live_id then
    state.position = 0
    state.current_entry = nil
    return nil, true
  end
  for position, entry_id in ipairs(nav_index()) do
    if entry_id == id then
      local entry = load_at_position(position)
      if entry then
        state.position = position
        state.current_entry = entry
      end
      return entry, false
    end
  end
  return nil, false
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

--- What an entry's result amounts to: "1,234 rows", "3 rows affected", "rows not saved", nil for
--- an error or a result without counts
---@param result table|nil
---@return string|nil
local function outcome_text(result)
  if type(result) ~= "table" then
    return nil
  end
  local format = require("abcql.ui.format")
  if result.query_type == "write" then
    if result.matched_rows and result.matched_rows > 0 then
      return string.format("%d matched • %d changed", result.matched_rows, result.changed_rows or 0)
    end
    local affected = result.affected_rows or 0
    return string.format("%d %s affected", affected, affected == 1 and "row" or "rows")
  end
  if result.row_count == nil then
    return nil
  end
  local text = format.format_row_count(result.row_count)
  if result.rows_omitted then
    text = text .. " (rows not saved in history)"
  elseif result.truncated then
    text = text .. " (max_rows limit)"
  end
  return text
end

--- The lines of a history entry's preview: where and when it ran and its outcome as SQL comments,
--- then the whole query, so the text stays SQL.
---@param entry table A `get_recent` item (or a full entry)
---@return string[]
function History.preview_lines(entry)
  local lines = {}
  local where = entry.datasource or "(no datasource)"
  if entry.database and entry.database ~= vim.NIL and entry.database ~= "" then
    where = where .. " / " .. entry.database
  end
  table.insert(lines, "-- " .. where)

  local facts = {}
  if entry.timestamp then
    table.insert(facts, require("abcql.ui.format").format_timestamp(entry.timestamp))
  end
  local result = type(entry.result) == "table" and entry.result or nil
  if entry.error == nil or entry.error == vim.NIL then
    local outcome = outcome_text(result)
    if outcome then
      table.insert(facts, outcome)
    end
  end
  if result and result.duration_ms then
    table.insert(facts, require("abcql.ui.format").format_duration(result.duration_ms))
  end
  if #facts > 0 then
    table.insert(lines, "-- " .. table.concat(facts, " • "))
  end

  if entry.error ~= nil and entry.error ~= vim.NIL then
    local message = vim.split(vim.trim(tostring(entry.error)), "\n")
    table.insert(lines, "-- ERROR: " .. message[1])
    for i = 2, #message do
      table.insert(lines, "--   " .. message[i])
    end
  end

  table.insert(lines, "")
  vim.list_extend(lines, vim.split(vim.trim(entry.query or ""), "\n"))
  return lines
end

--- A scratch buffer holding an entry's preview, highlighted as SQL. 'filetype' is set without
--- firing FileType, so neither abcql (datasource, language server) nor other SQL tooling attaches
--- to it; pickers read the filetype (fzf-lua's native previewer hands it to bat).
---@param entry table
---@return integer buf
local function preview_buffer(entry)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, History.preview_lines(entry))
  vim.bo[buf].modifiable = false
  vim.api.nvim_buf_call(buf, function()
    vim.cmd("noautocmd setlocal filetype=sql")
  end)
  if not pcall(vim.treesitter.start, buf, "sql") then
    vim.bo[buf].syntax = "sql"
  end
  return buf
end

--- Open a picker (vim.ui.select) over recent history entries and act on the choice:
--- re-run, insert into the editor, or show the stored result. Each entry is one line (status,
--- time, datasource, the start of the query); pickers that support `preview_item` (Neovim 0.12.2+,
--- e.g. fzf-lua) show the whole query and its outcome. Entries are listed without their rows.
---@param opts? { limit: number?, bufnr: number? }
function History.pick(opts)
  opts = opts or {}
  local entries = History.get_recent(opts.limit or 50)
  if #entries == 0 then
    vim.notify("abcql: no query history", vim.log.levels.INFO)
    return
  end

  -- one preview buffer per entry for this pick, deleted once it ends
  local previews = {}
  local function drop_previews()
    for _, buf in pairs(previews) do
      if vim.api.nvim_buf_is_valid(buf) then
        pcall(vim.api.nvim_buf_delete, buf, { force = true })
      end
    end
    previews = {}
  end

  vim.ui.select(entries, {
    prompt = "Query history:",
    kind = "abcql.history",
    format_item = function(entry)
      return string.format(
        "%s %s  %-12s  %s",
        entry.success and "✓" or "✖",
        os.date("%Y-%m-%d %H:%M", entry.timestamp),
        entry.datasource or "",
        entry.query_preview
      )
    end,
    preview_item = function(entry)
      if not entry then
        return {}
      end
      local buf = previews[entry.id]
      if not buf or not vim.api.nvim_buf_is_valid(buf) then
        buf = preview_buffer(entry)
        previews[entry.id] = buf
      end
      return { buf = buf, pos = { 1, 0 } }
    end,
  }, function(choice)
    -- the picker's windows are closed by now; scheduled in case one still shows a preview buffer
    vim.schedule(drop_previews)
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

--- Summaries of recent history entries (for the picker), read without their result rows
---@param limit number|nil Maximum number of entries to return (default 20)
---@return table[] entries Array of {id, timestamp, query, query_preview, datasource, database,
---  success, error, result} where `result` has no `rows`
function History.get_recent(limit)
  limit = limit or 20
  local index = get_index()
  local entries = {}

  for i = 1, math.min(limit, #index) do
    local entry = load_at_position(i, { rows = false })
    if entry then
      local query = entry.query or ""
      local query_preview = vim.trim((query:gsub("%s+", " ")))
      if #query_preview > 50 then
        query_preview = query_preview:sub(1, 50) .. "..."
      end
      local err = entry.error ~= vim.NIL and entry.error or nil
      table.insert(entries, {
        id = entry.id,
        timestamp = entry.timestamp,
        query = query,
        query_preview = query_preview,
        datasource = entry.datasource,
        database = entry.database ~= vim.NIL and entry.database or nil,
        success = err == nil,
        error = err,
        result = type(entry.result) == "table" and entry.result or nil,
      })
    end
  end

  return entries
end

return History
