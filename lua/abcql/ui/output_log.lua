--- The Output tab: a log of every statement run in this Neovim session, newest last.
---
--- Each run is one entry: a header (when, where, how many statements), then every statement as
--- it was sent with its own outcome on the line below it. A batch therefore shows what each of
--- its statements did, not only the last one. Entries are kept in memory (history keeps the
--- results on disk), capped at MAX_ENTRIES; the buffer is the UI's output buffer, attached with
--- OutputLog.attach, and is rewritten one entry at a time.
---@class abcql.ui.OutputLog
local OutputLog = {}

--- Entries kept; the oldest is dropped beyond this
OutputLog.MAX_ENTRIES = 500
--- SQL lines shown per statement; the rest is summarised in one line
OutputLog.MAX_SQL_LINES = 40

OutputLog.ns = vim.api.nvim_create_namespace("abcql_output_log")

local PLACEHOLDER = "-- no queries run yet in this session"

---@class abcql.ui.OutputLog.Statement
---@field sql string The SQL as sent
---@field location abcql.UI.Location|nil Where it starts in its buffer
---@field history_id string|nil Its history entry (its result, or its error)
---@field outcome { text: string, group: string }|nil nil: no outcome (not reported)

---@class abcql.ui.OutputLog.Entry
---@field id number
---@field time integer os.time() it started
---@field label string|nil "datasource/database"
---@field session string|nil Persistent session state ("session 42 · transaction open")
---@field statements abcql.ui.OutputLog.Statement[]
---@field running boolean
---@field error string|nil An error naming no statement (cancelled, connection failed)
---@field error_history_id string|nil
---@field kinds (number|"header"|"error"|false)[] What each of its rendered lines belongs to
---@field line_count number Lines it takes in the buffer

local state = {
  ---@type abcql.ui.OutputLog.Entry[]
  entries = {},
  next_id = 1,
  buf = nil,
}

--- "name/database" of a datasource
--- @param ds Datasource|nil
--- @return string|nil
local function datasource_label(ds)
  if not (ds and ds.name) then
    return nil
  end
  local db = ds.adapter and ds.adapter.config and ds.adapter.config.database
  if db and db ~= "" then
    return ds.name .. "/" .. db
  end
  return ds.name
end

--- @param ms number
--- @return string
local function format_duration(ms)
  if ms >= 1000 then
    return string.format("%.2fs", ms / 1000)
  end
  return string.format("%dms", math.floor(ms))
end

--- @param n number
--- @param one string
--- @param many string
--- @return string
local function count(n, one, many)
  return require("abcql.ui.format").format_number(n) .. " " .. (n == 1 and one or many)
end

--- What a statement's result amounts to: "✓ 1 row affected • 3ms", "✓ 42 rows • auto LIMIT
--- 1000 • 5ms", "✓ OK • 1ms" (a statement without a result set: COMMIT, SET, DDL)
--- @param result QueryResult
--- @return { text: string, group: string }
function OutputLog.outcome_of(result)
  local parts, group = {}, "AbcqlSuccess"
  if result.query_type == "write" then
    local affected = count(result.affected_rows or 0, "row affected", "rows affected")
    local warnings = result.warnings or 0
    if warnings > 0 then
      affected = affected .. " · " .. count(warnings, "warning", "warnings")
      group = "AbcqlWarning"
    end
    table.insert(parts, affected)
  elseif result.headers and #result.headers > 0 then
    local rows = count(#(result.rows or {}), "row", "rows")
    if result.truncated then
      rows = rows .. " (max_rows limit)"
      group = "AbcqlTruncated"
    end
    table.insert(parts, rows)
    if result.auto_limit then
      table.insert(parts, "auto LIMIT " .. result.auto_limit)
    end
  else
    table.insert(parts, "OK")
  end
  if result.duration_ms then
    table.insert(parts, format_duration(result.duration_ms))
  end
  return { text = "✓ " .. table.concat(parts, " • "), group = group }
end

--- @param err string
--- @return { text: string, group: string }
local function error_outcome(err)
  return { text = "✗ " .. err, group = "AbcqlError" }
end

--- The lines of an entry and their highlights (0-based line within the entry)
--- @param entry abcql.ui.OutputLog.Entry
--- @param first boolean The first entry in the log (no blank line before it)
--- @return string[] lines
--- @return { [1]: number, [2]: string }[] marks Line and group (whole line)
--- @return (number|"header"|"error"|false)[] kinds
local function render_entry(entry, first)
  local lines, marks, kinds = {}, {}, {}
  local function add(text, group, kind)
    table.insert(lines, text)
    table.insert(kinds, kind)
    if group then
      table.insert(marks, { #lines - 1, group })
    end
  end

  if not first then
    add("", nil, false)
  end
  local header = { require("abcql.ui.format").format_timestamp(entry.time) }
  if entry.label then
    table.insert(header, entry.label)
  end
  if entry.session then
    table.insert(header, entry.session)
  end
  if #entry.statements > 1 then
    table.insert(header, #entry.statements .. " statements")
  end
  add("-- " .. table.concat(header, " • "), "AbcqlQueryLabel", "header")

  for i, stmt in ipairs(entry.statements) do
    local sql = vim.split(vim.trim(stmt.sql), "\n")
    local shown = #sql
    if shown > OutputLog.MAX_SQL_LINES then
      shown = OutputLog.MAX_SQL_LINES - 1
    end
    for l = 1, shown do
      add(sql[l], nil, i)
    end
    if shown < #sql then
      add(string.format("-- … %d more lines", #sql - shown), "AbcqlHint", i)
    end

    local outcome = stmt.outcome
    if outcome then
      for n, text in ipairs(vim.split(outcome.text, "\n")) do
        add((n == 1 and "-- " or "--   ") .. text, outcome.group, i)
      end
    end
  end

  if entry.running then
    -- A batch reports nothing until it ends, so the whole entry is running
    add("-- ⟳ running… (<C-c> cancel)", "AbcqlRunning", false)
  end
  if entry.error then
    for n, text in ipairs(vim.split(entry.error, "\n")) do
      add((n == 1 and "-- ✗ " or "--   ") .. text, "AbcqlError", "error")
    end
  end
  return lines, marks, kinds
end

--- @return boolean
local function attached()
  return state.buf ~= nil and vim.api.nvim_buf_is_valid(state.buf)
end

--- 0-based buffer line where an entry starts
--- @param index number
--- @return number
local function offset_of(index)
  local offset = 0
  for i = 1, index - 1 do
    offset = offset + state.entries[i].line_count
  end
  return offset
end

--- Windows showing the log whose cursor is on its last line (they follow new entries)
--- @return number[]
local function windows_at_end()
  local wins = {}
  local last = vim.api.nvim_buf_line_count(state.buf)
  for _, win in ipairs(vim.fn.win_findbuf(state.buf)) do
    if #state.entries <= 1 or vim.api.nvim_win_get_cursor(win)[1] >= last then
      table.insert(wins, win)
    end
  end
  return wins
end

--- Replace buffer lines [start, stop) (stop -1: to the end) and highlight the new ones
--- @param start number
--- @param stop number
--- @param lines string[]
--- @param marks { [1]: number, [2]: string }[]
local function set_lines(start, stop, lines, marks)
  local buf = state.buf
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_clear_namespace(buf, OutputLog.ns, start, stop)
  vim.api.nvim_buf_set_lines(buf, start, stop, false, lines)
  vim.bo[buf].modifiable = false
  for _, mark in ipairs(marks) do
    pcall(vim.api.nvim_buf_set_extmark, buf, OutputLog.ns, start + mark[1], 0, {
      end_row = start + mark[1] + 1,
      end_col = 0,
      hl_group = mark[2],
      hl_eol = true,
    })
  end
end

--- (Re)render one entry: in the buffer when one is attached, and its line count either way
--- @param index number
--- @param old_count number|nil Lines it took before (nil: it is new, appended at the end)
local function write(index, old_count)
  local entry = state.entries[index]
  local lines, marks, kinds = render_entry(entry, index == 1)
  entry.kinds = kinds
  entry.line_count = #lines
  if not attached() then
    return
  end

  local follow = windows_at_end()
  local start = offset_of(index)
  if index == 1 and old_count == nil then
    -- The first entry replaces the placeholder
    set_lines(0, -1, lines, marks)
  else
    set_lines(start, start + (old_count or 0), lines, marks)
  end
  local last = vim.api.nvim_buf_line_count(state.buf)
  for _, win in ipairs(follow) do
    pcall(vim.api.nvim_win_set_cursor, win, { last, 0 })
  end
end

--- Render the whole log into the attached buffer
local function render_all()
  if not attached() then
    return
  end
  if #state.entries == 0 then
    set_lines(0, -1, { PLACEHOLDER }, { { 0, "AbcqlHint" } })
    return
  end
  local lines, marks = {}, {}
  for i, entry in ipairs(state.entries) do
    local entry_lines, entry_marks, kinds = render_entry(entry, i == 1)
    entry.kinds = kinds
    entry.line_count = #entry_lines
    for _, mark in ipairs(entry_marks) do
      table.insert(marks, { mark[1] + #lines, mark[2] })
    end
    vim.list_extend(lines, entry_lines)
  end
  set_lines(0, -1, lines, marks)
end

--- Show the log in a buffer (the results window's Output tab); it is kept up to date from now on
--- @param buf number
function OutputLog.attach(buf)
  state.buf = buf
  render_all()
end

--- @param id number
--- @return number|nil index
--- @return abcql.ui.OutputLog.Entry|nil
local function find(id)
  for i, entry in ipairs(state.entries) do
    if entry.id == id then
      return i, entry
    end
  end
  return nil, nil
end

--- Drop the oldest entries beyond MAX_ENTRIES
local function prune()
  while #state.entries > OutputLog.MAX_ENTRIES do
    local dropped = table.remove(state.entries, 1)
    if attached() then
      set_lines(0, dropped.line_count, {}, {})
    end
    -- The new first entry loses its leading blank line
    write(1, state.entries[1].line_count)
  end
end

--- Log a run that is starting: its statements show "running…" until OutputLog.finish
--- @param opts { datasource: Datasource|nil, statements: { sql: string, location: abcql.UI.Location|nil }[] }
--- @return number id
function OutputLog.start(opts)
  local entry = {
    id = state.next_id,
    time = os.time(),
    label = datasource_label(opts.datasource),
    statements = {},
    running = true,
    kinds = {},
    line_count = 0,
  }
  state.next_id = state.next_id + 1
  for _, stmt in ipairs(opts.statements) do
    table.insert(entry.statements, { sql = stmt.sql, location = stmt.location })
  end
  table.insert(state.entries, entry)
  write(#state.entries, nil)
  prune()
  return entry.id
end

---@class abcql.ui.OutputLog.Finish
---@field results QueryResult[]|nil One per statement that succeeded, in order
---@field history_ids (string|nil)[]|nil Their history entries
---@field err string|nil
---@field failed number|nil 1-based statement the error belongs to (nil: it names none)
---@field error_history_id string|nil History entry of the error
---@field session table|nil The persistent session's state after the run

--- Record how a run ended: each statement that ran gets its outcome, the failing one its
--- error, the ones after it "not run"; an error naming no statement goes after them all.
--- @param id number From OutputLog.start
--- @param outcome abcql.ui.OutputLog.Finish
function OutputLog.finish(id, outcome)
  local index, entry = find(id)
  if not (index and entry) then
    return -- dropped by the cap while it ran
  end
  local old_count = entry.line_count
  entry.running = false
  local history_ids = outcome.history_ids or {}
  for i, result in ipairs(outcome.results or {}) do
    local stmt = entry.statements[i]
    if stmt then
      stmt.outcome = OutputLog.outcome_of(result)
      stmt.history_id = history_ids[i]
    end
  end
  if outcome.err then
    local failed = outcome.failed and entry.statements[outcome.failed]
    if failed then
      failed.outcome = error_outcome(outcome.err)
      failed.history_id = outcome.error_history_id
      for i = outcome.failed + 1, #entry.statements do
        entry.statements[i].outcome = { text = "– not run", group = "AbcqlHint" }
      end
    elseif #entry.statements == 1 then
      entry.statements[1].outcome = error_outcome(outcome.err)
      entry.statements[1].history_id = outcome.error_history_id
    else
      entry.error = outcome.err
      entry.error_history_id = outcome.error_history_id
    end
  end
  local session = outcome.session
  if session and session.connection_id then
    entry.session = "session " .. tostring(session.connection_id)
    if session.in_transaction then
      entry.session = entry.session .. " · transaction open"
    end
  end
  write(index, old_count)
end

--- Log a run that has already ended (OutputLog.start then OutputLog.finish)
--- @param opts { datasource: Datasource|nil, statements: { sql: string, location: abcql.UI.Location|nil }[] }
--- @param outcome abcql.ui.OutputLog.Finish
--- @return number id
function OutputLog.add(opts, outcome)
  local id = OutputLog.start(opts)
  OutputLog.finish(id, outcome)
  return id
end

--- The entry and statement a 1-based buffer line belongs to. On a header, the first
--- statement; on an error naming no statement, none (the entry's error_history_id applies).
--- @param line number
--- @return abcql.ui.OutputLog.Entry|nil entry
--- @return abcql.ui.OutputLog.Statement|nil statement
function OutputLog.at_line(line)
  local offset = 0
  for _, entry in ipairs(state.entries) do
    if line <= offset + entry.line_count then
      local kind = entry.kinds[line - offset]
      if kind == "header" then
        return entry, entry.statements[1]
      elseif type(kind) == "number" then
        return entry, entry.statements[kind]
      end
      return entry, nil
    end
    offset = offset + entry.line_count
  end
  return nil, nil
end

--- 1-based buffer line of the statement whose history entry is `history_id` (its first SQL
--- line), nil when the log has none
--- @param history_id string|nil
--- @return number|nil
function OutputLog.line_of(history_id)
  if not history_id then
    return nil
  end
  local offset = 0
  for _, entry in ipairs(state.entries) do
    for i, stmt in ipairs(entry.statements) do
      if stmt.history_id == history_id then
        for l, kind in ipairs(entry.kinds) do
          if kind == i then
            return offset + l
          end
        end
      end
    end
    if entry.error_history_id == history_id then
      for l, kind in ipairs(entry.kinds) do
        if kind == "error" then
          return offset + l
        end
      end
    end
    offset = offset + entry.line_count
  end
  return nil
end

--- The logged entries, oldest first
--- @return abcql.ui.OutputLog.Entry[]
function OutputLog.entries()
  return state.entries
end

--- Empty the log
function OutputLog.clear()
  state.entries = {}
  render_all()
end

return OutputLog
