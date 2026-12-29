---@class abcql.UI
local UI = {}

---@alias abcql.UI.LayoutOpts { editor_buf: number?, editor_buf_owned: boolean? }
--- Where the statement a result came from starts in the editor: `text` begins at (`line`, `col`)
---@alias abcql.UI.Location { bufnr: number, line: number, col: number, text: string }

--- `batch_position` ("statement 2 of 3") says which statement of a batch the result is
---@alias abcql.UI.DisplayOpts { query: string?, datasource: Datasource?, history_position: string?, history_id: string?, executed_at: integer?, location: abcql.UI.Location?, batch_position: string?, tables: string[]? }

-- Augroup for all UI-related autocmds (WinClosed, BufEnter guards)
local AUGROUP = vim.api.nvim_create_augroup("abcql_ui", { clear = true })

local RESULTS_BUF_NAME = "[abcql] Query Results"
local OUTPUT_BUF_NAME = "[abcql] Query Output"

-- State management for the abcql UI
-- This table tracks all buffers, windows, and visibility state for the UI components
local state = {
  -- Buffer IDs for the main components
  -- editor_buf follows the buffer shown in the editor window; owned_editor_buf is the scratch
  -- console abcql created (deleted on close), if any
  editor_buf = nil,
  owned_editor_buf = nil,
  results_buf = nil,
  datasource_tree_buf = nil,

  -- The results window has two tabs: "result" shows results_buf (the table), "output" shows
  -- output_buf (the session's query log, abcql.ui.output_log)
  output_buf = nil,
  results_tab = "result",
  -- 1-based Output line to put the cursor on when the tab is next shown (the statement of the
  -- result on screen after history navigation); nil leaves the cursor where it is
  output_focus = nil,

  -- Window IDs for the main components
  editor_win = nil,
  results_win = nil,
  datasource_tree_win = nil,

  -- Visibility state for togglable components
  -- editor is always visible when UI is open
  results_visible = false,
  data_source_tree_visible = false,

  -- Current query results (for export functionality)
  current_results = nil,

  -- Local sort/filter over current_results (abcql.ui.view) and the indices it leaves visible,
  -- in display order; cell features and export resolve rows through visible_rows
  current_view = nil,
  visible_rows = nil,

  -- Display options of the result on screen (live or history), used to re-render it
  display_opts = nil,

  -- Column widths for current results (for cell detection)
  current_widths = nil,

  -- 1-indexed buffer line of the table's top border (cells start 3 lines below)
  table_top_line = nil,
  -- Layout the current table was rendered with (abcql.ui.format.layouts)
  current_layout = nil,

  -- How result tables are drawn: "grid" (one line per row) or "vertical" (one block per record).
  -- Kept for the results that follow, until toggled again or the UI is closed
  results_view = "grid",
  -- Layout of the vertical result on screen (abcql.ui.vertical), nil when the buffer shows
  -- anything else. The grid's geometry above is unset meanwhile
  vertical = nil,
  -- The results window's own values of the options a vertical result (or the sticky header)
  -- changes, as they were when it opened
  results_win_options = nil,

  -- Winbar text for the results window (context of the displayed result), and the arguments it
  -- was built from so switching tabs can rebuild it
  results_winbar = "",
  winbar_args = nil,

  -- The live (non-history) result -- a table or an error string -- and its display options,
  -- restored when history navigation comes back to the newest
  live_result = nil,
  live_display_opts = nil,

  -- Timer driving the "Running…" indicator
  running_timer = nil,
  -- Buffer position (0-based line, byte col) the shown error points at, for gd
  error_spot = nil,
}

--- Read the `ui` config section with defaults for anything missing
--- @return abcql.Config.UI
local function ui_config()
  local defaults = {
    results_height = 0.4,
    tree_width = 0.3,
    icons = true,
    cell_max_width = 50,
    table_style = "minimal",
    row_numbers = true,
  }
  local ok, config = pcall(require, "abcql.config")
  if not ok or type(config.ui) ~= "table" then
    return defaults
  end
  return vim.tbl_extend("keep", config.ui, defaults)
end

--- Check if the UI layout is valid (editor window exists and is usable)
--- @return boolean
function UI.is_valid()
  return state.editor_win ~= nil
    and vim.api.nvim_win_is_valid(state.editor_win)
    and state.editor_buf ~= nil
    and vim.api.nvim_buf_is_valid(state.editor_buf)
end

--- Escape a string for use inside 'winbar' / 'statusline'
--- @param text string
--- @return string
local function escape_statusline(text)
  return (text:gsub("%%", "%%%%"))
end

--- Resolve the results window height from config (fraction of the screen or absolute lines)
--- @return number
--- Width of the tree panel: `ui.tree_width` as a fraction of the screen (below 1) or in columns
--- @return number
local function tree_width()
  local configured = ui_config().tree_width
  if type(configured) ~= "number" or configured <= 0 then
    configured = 0.3
  end
  local width = configured < 1 and math.floor(vim.o.columns * configured) or math.floor(configured)
  return math.max(10, math.min(width, vim.o.columns - 20))
end

local function results_height()
  local configured = ui_config().results_height
  local total_height = vim.o.lines - vim.o.cmdheight - 2 -- Account for statusline and tabline
  if type(configured) ~= "number" or configured <= 0 then
    configured = 0.4
  end
  if configured < 1 then
    return math.max(3, math.floor(total_height * configured))
  end
  return math.max(3, math.min(math.floor(configured), total_height - 3))
end

--- Create the query editor buffer
--- @return number buf Buffer ID
local function create_editor_buffer()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(buf, "[abcql] SQL console")
  vim.bo[buf].filetype = "sql"
  vim.bo[buf].buftype = ""
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false

  -- Insert initial content into the editor buffer
  local initial_lines = {
    "-- abcql SQL Console",
    "",
    "show tables;",
    "",
  }
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, initial_lines)

  return buf
end

--- Apply the standard window-local options for a panel window
--- @param win number
--- @param opts? { sidescroll: boolean }
local function apply_panel_win_options(win, opts)
  opts = opts or {}
  vim.wo[win].wrap = false
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].spell = false
  vim.wo[win].signcolumn = "no"
  vim.wo[win].colorcolumn = ""
  vim.wo[win].foldcolumn = "0"
  vim.wo[win].list = false
  if opts.sidescroll then
    -- 'sidescroll' itself is global (Neovim defaults it to 1); only the offset is window-local
    vim.wo[win].sidescrolloff = 5
  end
end

--- Right-aligned winbar hint (results and tree panels) pointing at the `g?` keys legend
local KEYS_LABEL = "%#AbcqlFooter#g? keys %*"
local KEYS_HINT = "%= " .. KEYS_LABEL

--- Set the results window winbar (no-op when the window is hidden)
--- @param text string Already-escaped winbar text
local function set_results_winbar(text)
  state.results_winbar = text
  if state.results_win and vim.api.nvim_win_is_valid(state.results_win) then
    vim.wo[state.results_win].winbar = text
  end
end

--- "name/database" label of the datasource a result came from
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

--- Status glyph at the start of the status chip, by outcome
local STATUS_GLYPHS = {
  ok = { "✓", "AbcqlSuccess" },
  error = { "✗", "AbcqlError" },
  running = { "⟳", "AbcqlRunning" },
}

--- Text and highlight group of a winbar part
---@alias abcql.ui.WinbarSegment { [1]: string, [2]: string|nil }

--- What the results winbar shows besides the tabs and where the result came from
---@class abcql.ui.ResultsBar
---@field status "ok"|"error"|"running"|nil Outcome glyph of the status chip (no chip before the first query)
---@field main abcql.ui.WinbarSegment[]|nil Status chip text after the glyph (row count, "error"...)
---@field chips { glyph: string, glyph_group: string, text: string }[]|nil Filter and sort chips
---@field limit abcql.ui.WinbarSegment|nil "auto LIMIT"
---@field duration abcql.ui.WinbarSegment|nil
---@field stale abcql.ui.WinbarSegment|nil While a query runs: what the dimmed previous result is
---@field note abcql.ui.WinbarSegment[]|nil Last item on the right ("no query yet", "<C-c> cancel")

--- @param segments abcql.ui.WinbarSegment[]
--- @return number
local function segments_width(segments)
  local width = 0
  for _, seg in ipairs(segments) do
    width = width + vim.fn.strdisplaywidth(seg[1])
  end
  return width
end

--- @param segments abcql.ui.WinbarSegment[]
--- @param chip boolean|nil Draw on the chip background
--- @return string
local function render_segments(segments, chip)
  local highlights = require("abcql.ui.highlights")
  local out = {}
  for _, seg in ipairs(segments) do
    local group = chip and highlights.chip_group(seg[2]) or seg[2]
    table.insert(out, (group and ("%#" .. group .. "#") or "") .. escape_statusline(seg[1]))
  end
  return table.concat(out) .. (chip and "" or "%*")
end

--- A chip: the segments padded by one space on the AbcqlChip background
--- @param segments abcql.ui.WinbarSegment[]
--- @return abcql.ui.WinbarSegment[]
local function chip_segments(segments)
  local out = { { " ", "AbcqlChip" } }
  vim.list_extend(out, segments)
  table.insert(out, { " ", "AbcqlChip" })
  return out
end

--- Between the Result/Output tabs and the chips
local TABS_DIVIDER = "  │ "

--- Build the results winbar. Left: the Result/Output tabs, then chips for the status (glyph and
--- row count), the auto LIMIT and the duration, each filter and the sort, and the history
--- position. Right: the view when it isn't the grid, where the result came from and the keys hint.
--- When the window is too narrow the view goes first (it shows), then the datasource, then the
--- duration; the chips stay.
--- @param opts abcql.UI.DisplayOpts
--- @param bar abcql.ui.ResultsBar
--- @param width number|nil Window width (nil: no dropping)
--- @return string
local function build_results_winbar(opts, bar, width)
  local tabs = {}
  for _, tab in ipairs({ { "result", "Result" }, { "output", "Output" } }) do
    local group = state.results_tab == tab[1] and "AbcqlTabActive" or "AbcqlTabInactive"
    table.insert(tabs, { tab[2], group })
  end
  -- Tabs are underlined text, not chips, so they don't read as one more pill
  local tabs_text = " " .. render_segments({ tabs[1] }) .. "  " .. render_segments({ tabs[2] })
  local left_width = 1 + segments_width(tabs) + 2 + vim.fn.strdisplaywidth(TABS_DIVIDER)

  -- Chips, each rendered on its own; separated by a space
  local chips = {}
  local glyph = STATUS_GLYPHS[bar.status]
  if glyph then
    local segs = { { glyph[1], glyph[2] } }
    if bar.main and #bar.main > 0 then
      table.insert(segs, { " ", "AbcqlChip" })
      vim.list_extend(segs, bar.main)
    end
    table.insert(chips, chip_segments(segs))
  end
  local left_parts = {}
  for _, segs in ipairs(chips) do
    table.insert(left_parts, render_segments(segs, true) .. "%*")
    left_width = left_width + segments_width(segs) + 1
  end
  -- Right after the row count they qualify, not across a wide window: one chip each for the
  -- auto LIMIT and the duration. Filled in once it is known whether the duration fits.
  local facts_index = #left_parts + 1
  local show_duration = bar.duration ~= nil
  local function facts_chips()
    local out = {}
    for _, seg in ipairs({ bar.limit or false, show_duration and bar.duration or false }) do
      if seg then
        table.insert(out, chip_segments({ seg }))
      end
    end
    return out
  end
  local function facts_width()
    local total = 0
    for _, segs in ipairs(facts_chips()) do
      total = total + segments_width(segs) + 1
    end
    return total
  end
  for _, c in ipairs(bar.chips or {}) do
    local segs = chip_segments({ { c.glyph, c.glyph_group }, { " " .. c.text, "AbcqlChip" } })
    table.insert(left_parts, render_segments(segs, true) .. "%*")
    left_width = left_width + segments_width(segs) + 1
  end
  if opts.batch_position then
    -- Which statement of a batch the result is (the Output tab lists them all)
    local segs = chip_segments({ { "≡", "AbcqlHint" }, { " " .. opts.batch_position, "AbcqlChip" } })
    table.insert(left_parts, render_segments(segs, true) .. "%*")
    left_width = left_width + segments_width(segs) + 1
  end
  if opts.history_position then
    -- A replayed result says so in its own chip, after the status
    local segs = chip_segments({ { "↶", "AbcqlHistory" }, { " " .. opts.history_position, "AbcqlChip" } })
    table.insert(left_parts, render_segments(segs, true) .. "%*")
    left_width = left_width + segments_width(segs) + 1
  end

  -- Right side, by drop priority
  local label = datasource_label(opts.datasource)
  local items = {
    -- The grid is the default, so only the vertical view is named
    view = state.results_view == "vertical" and state.results_tab == "result" and { "☰ vertical", "AbcqlHint" }
      or nil,
    datasource = label and { label, opts.datasource.highlight or "AbcqlDatasource" } or nil,
    stale = bar.stale,
    note = bar.note,
  }
  local order = { "view", "datasource", "stale", "note" }
  local keys_width = vim.fn.strdisplaywidth("  g? keys ")
  local function right_segments()
    local segs = {}
    for _, key in ipairs(order) do
      if items[key] then
        if #segs > 0 then
          table.insert(segs, { " · ", "AbcqlBorder" })
        end
        if key == "note" then
          vim.list_extend(segs, items[key])
        else
          table.insert(segs, items[key])
        end
      end
    end
    return segs
  end
  for _, key in ipairs({ "view", "datasource", "stale", "duration" }) do
    if width and left_width + facts_width() + segments_width(right_segments()) + keys_width > width then
      if key == "duration" then
        show_duration = false
      else
        items[key] = nil
      end
    end
  end
  for i, segs in ipairs(facts_chips()) do
    table.insert(left_parts, facts_index + i - 1, render_segments(segs, true) .. "%*")
  end

  -- %< truncates the chips, never the tabs, when the window is still too narrow
  local left = tabs_text
  if #left_parts > 0 then
    left = left .. "%<" .. render_segments({ { TABS_DIVIDER, "AbcqlBorder" } }) .. table.concat(left_parts, " ")
  end
  local right = right_segments()
  return left .. "%=" .. (#right > 0 and render_segments(right) or "") .. "  " .. KEYS_LABEL
end

--- Width of the results window, nil when it is hidden
--- @return number|nil
local function results_width()
  if state.results_win and vim.api.nvim_win_is_valid(state.results_win) then
    return vim.api.nvim_win_get_width(state.results_win)
  end
  return nil
end

--- Build and set the results winbar, remembering its arguments for tab switches and resizes
--- @param opts abcql.UI.DisplayOpts
--- @param bar abcql.ui.ResultsBar
local function update_results_winbar(opts, bar)
  state.winbar_args = { opts, bar }
  set_results_winbar(build_results_winbar(opts, bar, results_width()))
end

--- Rebuild the results winbar from its last arguments (tab switch, window resized)
local function rebuild_results_winbar()
  if state.winbar_args then
    set_results_winbar(build_results_winbar(state.winbar_args[1], state.winbar_args[2], results_width()))
  end
end

--- Plain-text summary of a bar: "2/1,000 • auto LIMIT • 27ms"
--- @param bar abcql.ui.ResultsBar
--- @return string
local function bar_summary(bar)
  local parts = {}
  local main = {}
  for _, seg in ipairs(bar.main or {}) do
    table.insert(main, seg[1])
  end
  if #main > 0 then
    table.insert(parts, table.concat(main))
  end
  for _, c in ipairs(bar.chips or {}) do
    table.insert(parts, c.glyph .. " " .. c.text)
  end
  for _, key in ipairs({ "limit", "duration" }) do
    if bar[key] then
      table.insert(parts, bar[key][1])
    end
  end
  return table.concat(parts, " • ")
end

--- Create the results buffer
--- @return number buf Buffer ID
local function create_results_buffer()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(buf, RESULTS_BUF_NAME)
  vim.bo[buf].buftype = "nofile"
  -- "hide", not "wipe": the panel can be toggled off and on without losing the buffer
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  vim.bo[buf].modifiable = false -- Results are read-only

  -- Setup highlight groups
  require("abcql.ui.highlights").setup()

  return buf
end

--- Create the output buffer (the Output tab: the session's query log)
--- @return number buf Buffer ID
local function create_output_buffer()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(buf, OUTPUT_BUF_NAME)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  vim.bo[buf].modifiable = false
  -- SQL highlighting without setting 'filetype', which would attach SQL language servers
  if not pcall(vim.treesitter.start, buf, "sql") then
    vim.bo[buf].syntax = "sql"
  end
  require("abcql.ui.output_log").attach(buf)
  return buf
end

--- Buffer shown by a results tab
--- @param tab "result"|"output"
--- @return number|nil
local function tab_buf(tab)
  return tab == "output" and state.output_buf or state.results_buf
end

--- Set the results window's options for what it shows: the Output tab and a vertical result wrap,
--- table rows must not. Called after every buffer swap, since Neovim keeps window options per buffer.
--- @param win number
local function apply_results_win_options(win)
  local output = state.results_tab == "output"
  local options = vim.tbl_extend("force", state.results_win_options or {}, { wrap = output })
  if not output then
    -- The sticky header covers the first line, so keep the cursor off it
    options.scrolloff = math.max(options.scrolloff or 0, 1)
    if state.vertical then
      options = vim.tbl_extend("force", options, require("abcql.ui.vertical").win_options(state.vertical))
    end
  end
  for name, value in pairs(options) do
    vim.wo[win][name] = value
  end
end

--- Show a tab in the results window (remembered while the window is hidden)
--- @param tab "result"|"output"
local function show_results_tab(tab)
  state.results_tab = tab
  local win, buf = state.results_win, tab_buf(tab)
  if win and vim.api.nvim_win_is_valid(win) and buf and vim.api.nvim_buf_is_valid(buf) then
    if vim.api.nvim_win_get_buf(win) ~= buf then
      vim.wo[win].winfixbuf = false
      vim.api.nvim_win_set_buf(win, buf)
      vim.wo[win].winfixbuf = true
    end
    apply_results_win_options(win)
    if tab == "output" then
      require("abcql.ui.sticky_header").hide()
      if state.output_focus then
        local line = math.min(state.output_focus, vim.api.nvim_buf_line_count(buf))
        vim.api.nvim_win_set_cursor(win, { line, 0 })
        vim.api.nvim_win_call(win, function()
          vim.cmd("normal! zt")
        end)
        state.output_focus = nil
      end
    end
  end
  rebuild_results_winbar()
end

--- Switch the results window between the Result and Output tabs
local function toggle_results_tab()
  show_results_tab(state.results_tab == "output" and "result" or "output")
end

--- Layout of the table on screen (boxed when nothing has been rendered yet)
--- @return abcql.ui.TableLayout
local function table_layout()
  return state.current_layout or require("abcql.ui.format").layouts.boxed
end

--- Byte offsets of each data cell on a table line: `prefix cell sep cell ... suffix`
--- (see abcql.ui.format.layouts; │ is 3 bytes in UTF-8).
--- @return { start: number, stop: number }[] 0-indexed byte ranges (stop exclusive)
local function cell_byte_ranges()
  local widths = state.current_widths or {}
  local layout = table_layout()
  local ranges = {}
  local cell_start = #layout.prefix
  for _, width in ipairs(widths) do
    local cell_end = cell_start + width
    table.insert(ranges, { start = cell_start, stop = cell_end })
    cell_start = cell_end + #layout.sep
  end
  return ranges
end

--- Index of the column whose cell contains a byte offset on a table line
--- @param col number 0-indexed byte position
--- @return number|nil
local function column_at_byte(col)
  for i, range in ipairs(cell_byte_ranges()) do
    if col >= range.start and col < range.stop then
      return i
    end
  end
  return nil
end

--- Number of data rows currently rendered (rows left visible by the view)
--- @return number
local function visible_row_count()
  return #(state.visible_rows or {})
end

--- Row (index into visible_rows) and column at a position of the results buffer, in either view.
--- Each is nil where there is none: no row on the header, no column in the gutter or on a record line
--- @param line number 1-based
--- @param col number 0-indexed byte position
--- @return number|nil index
--- @return number|nil col_idx
local function cell_at(line, col)
  if state.vertical then
    -- A whole line belongs to its field, so the cursor may be on the name too
    return require("abcql.ui.vertical").locate(state.vertical, line)
  end
  if not state.table_top_line then
    return nil, nil
  end
  local index = line - (state.table_top_line + table_layout().data_offset) + 1
  if index < 1 or index > visible_row_count() then
    return nil, column_at_byte(col)
  end
  return index, column_at_byte(col)
end

--- Column under the cursor on any line of the table (header and border lines included)
--- @return number|nil
local function column_at_cursor()
  local results = state.current_results
  if state.vertical then
    local _, col_idx = cell_at(vim.api.nvim_win_get_cursor(0)[1], 0)
    return col_idx
  end
  if not results or not results.headers or #results.headers == 0 or not state.table_top_line then
    return nil
  end
  local cursor = vim.api.nvim_win_get_cursor(0)
  -- (top border,) header, separator, data rows or the "no rows" line, (bottom border)
  local layout = table_layout()
  local table_end_line = state.table_top_line
    + layout.data_offset
    + math.max(visible_row_count(), 1)
    - (layout.boxed and 0 or 1)
  if cursor[1] < state.table_top_line or cursor[1] > table_end_line then
    return nil
  end
  return column_at_byte(cursor[2])
end

--- Get the cell content at the current cursor position in the results buffer
--- @return { row_idx: number, col_idx: number, header: string, value: any }|nil Cell info or nil if not on a data cell; row_idx indexes results.rows
local function get_cell_at_cursor()
  local results = state.current_results
  if not results or not results.headers or #results.headers == 0 then
    return nil
  end

  local cursor = vim.api.nvim_win_get_cursor(0)
  local index, col_idx = cell_at(cursor[1], cursor[2])
  if not index or not col_idx then
    return nil
  end
  local row_idx = state.visible_rows[index]
  local row = results.rows[row_idx]

  return {
    row_idx = row_idx,
    col_idx = col_idx,
    header = results.headers[col_idx],
    value = row[col_idx],
  }
end

--- Convert a cell value to its display string ("NULL" for SQL NULL)
local cell_to_string = require("abcql.db.nulls").text

--- Configured datasource of the shown result and the database its query ran in
--- @return Datasource|nil datasource
--- @return string|nil database
local function result_datasource()
  local shown = (state.display_opts or {}).datasource
  -- History entries carry only the datasource name and database
  local datasource = shown and shown.name and require("abcql.db").connectionRegistry:get_datasource(shown.name)
  if not datasource then
    return nil, nil
  end
  return datasource, shown.adapter and shown.adapter.config and shown.adapter.config.database
end

--- Follow the foreign key of the cell under the cursor: show the referenced row as a new
--- result (and history entry, so <C-o> goes back)
local function follow_foreign_key()
  local cell = get_cell_at_cursor()
  if not cell then
    vim.notify("abcql: no cell under cursor", vim.log.levels.INFO)
    return
  end
  local datasource, database = result_datasource()
  if not datasource then
    vim.notify("abcql: the datasource of this result is not configured", vim.log.levels.WARN)
    return
  end
  local query = (state.display_opts or {}).query
  require("abcql.db.follow").follow(datasource, database, query, state.current_results, cell.row_idx, cell.col_idx)
end

--- Longest a value may be to go in the cell popup's title ("dept_no = d009")
local POPUP_TITLE_VALUE = 40

--- Show a floating popup with the full cell content, sized to it, followed by the row its
--- foreign key references (fetched asynchronously; the popup grows when it arrives). A short
--- value goes in the title, and the referenced row then takes the body; the keys are in the
--- footer.
local function show_cell_popup()
  local cell = get_cell_at_cursor()

  if not cell then
    vim.notify("abcql: no cell under cursor", vim.log.levels.INFO)
    return
  end

  local value = cell_to_string(cell.value)
  local lines = vim.split(value, "\n")
  local titled = #lines == 1 and vim.fn.strdisplaywidth(value) <= POPUP_TITLE_VALUE
  local title = " " .. cell.header .. (titled and (" = " .. value) or "") .. " "
  local footer = " gf open  y yank  q close "

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)

  local max_width = math.min(80, vim.o.columns - 10)
  local max_height = math.min(20, vim.o.lines - 10)
  -- Fits the content and the title/footer, up to max_width x max_height (long lines wrap)
  local function size()
    local width = math.max(vim.fn.strdisplaywidth(title), vim.fn.strdisplaywidth(footer))
    local height = 0
    for _, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
      local w = vim.fn.strdisplaywidth(line) + 1
      width = math.max(width, w)
      height = height + math.max(1, math.ceil(w / max_width))
    end
    return math.min(width, max_width), math.max(math.min(height, max_height), 1)
  end
  local width, height = size()

  local win = vim.api.nvim_open_win(buf, true, {
    relative = "cursor",
    row = 1,
    col = 0,
    width = width,
    height = height,
    style = "minimal",
    border = "rounded",
    title = { { title, "AbcqlHeader" } },
    title_pos = "left",
    footer = {
      { " " },
      { "gf", "AbcqlHintKey" },
      { " open  ", "AbcqlHint" },
      { "y", "AbcqlHintKey" },
      { " yank  ", "AbcqlHint" },
      { "q", "AbcqlHintKey" },
      { " close ", "AbcqlHint" },
    },
    footer_pos = "right",
  })

  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true

  local function close()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_delete(buf, { force = true })
    end
  end

  for _, key in ipairs({ "q", "<Esc>" }) do
    vim.keymap.set("n", key, close, { buffer = buf })
  end
  vim.keymap.set("n", "y", function()
    vim.fn.setreg('"', value)
    vim.fn.setreg("+", value)
    close()
    vim.notify("abcql: cell yanked", vim.log.levels.INFO)
  end, { buffer = buf, desc = "Yank full cell value" })
  -- The results window's cursor is still on the cell
  vim.keymap.set("n", "gf", function()
    close()
    follow_foreign_key()
  end, { buffer = buf, desc = "Follow the foreign key" })

  local datasource, database = result_datasource()
  if datasource and not require("abcql.db.nulls").is_null(cell.value) then
    local results = state.current_results
    local query = (state.display_opts or {}).query
    local Follow = require("abcql.db.follow")
    -- A titled value is replaced by the first referenced row; others go under it
    local replace = titled
    Follow.preview(datasource, database, query, results, cell.row_idx, cell.col_idx, max_width, function(ref, names)
      if not vim.api.nvim_buf_is_valid(buf) then
        return
      end
      -- 0-based line of the "→ table.column" line
      local start
      if replace then
        replace = false
        start = 0
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, ref)
      else
        start = vim.api.nvim_buf_line_count(buf) + 1
        vim.api.nvim_buf_set_lines(buf, -1, -1, false, vim.list_extend({ "" }, ref))
      end
      local highlights = require("abcql.ui.highlights")
      highlights.add(buf, "AbcqlHint", start, 0, -1)
      for _, name in ipairs(names) do
        highlights.add(buf, "AbcqlHeader", start + name.line - 1, name.col_start, name.col_end)
      end
      if vim.api.nvim_win_is_valid(win) then
        local w, h = size()
        vim.api.nvim_win_set_config(win, { width = w, height = h })
      end
    end)
  end
end

--- Copy the cell/row/column under the cursor to the clipboard, asking for the export format
--- @param scope "cell"|"row"|"column"
local function yank(scope)
  require("abcql.export").export_current(nil, { clipboard = true, scope = scope })
end

--- Move the cursor to the next/previous field of a vertical result (wrapping across records). From
--- a record line that is the record's first field, or the previous record's last one
--- @param direction 1|-1
local function move_field(direction)
  local Vertical = require("abcql.ui.vertical")
  local layout = state.vertical
  local record, field = Vertical.locate(layout, vim.api.nvim_win_get_cursor(0)[1])
  if not record then
    return
  end
  local total = layout.records * layout.fields
  -- 0-based position among all fields; a record line sits just before its first field
  local position = (record - 1) * layout.fields + (field or 0) - 1
  if not field and direction < 0 then
    position = position + 1
  end
  position = (position + direction) % total
  record, field = math.floor(position / layout.fields) + 1, position % layout.fields + 1
  vim.api.nvim_win_set_cursor(0, { Vertical.line_of(layout, record, field), Vertical.value_start(layout, field) })
end

--- Move the cursor to the same column of the next/previous row (count times, stopping at the first
--- and last row): what j/k do in the grid, over a whole record in the vertical view
--- @param direction 1|-1
local function move_record(direction)
  local count = visible_row_count()
  if count == 0 then
    return
  end
  local cursor = vim.api.nvim_win_get_cursor(0)
  local index, col_idx = cell_at(cursor[1], cursor[2])
  if state.vertical then
    if not index then
      return
    end
    local Vertical = require("abcql.ui.vertical")
    local record = math.max(1, math.min(index + direction * vim.v.count1, count))
    local col = math.min(cursor[2], Vertical.value_start(state.vertical, col_idx))
    vim.api.nvim_win_set_cursor(0, { Vertical.line_of(state.vertical, record, col_idx), col })
    return
  end
  if not state.table_top_line then
    return
  end
  local data_start_line = state.table_top_line + table_layout().data_offset
  -- The header counts as the row before the first one, the bottom border as the one after the last
  local row = math.max(0, math.min(cursor[1] - data_start_line + 1, count + 1))
  local target = row + direction * vim.v.count1
  if (row == 0 and direction < 0) or (row > count and direction > 0) then
    return
  end
  local line = data_start_line + math.max(1, math.min(target, count)) - 1
  local col = vim.fn.virtcol2col(0, line, vim.fn.virtcol(".")) - 1
  vim.api.nvim_win_set_cursor(0, { line, math.max(col, 0) })
end

--- Move the cursor to the next/previous cell (wrapping across rows)
--- @param direction 1|-1
local function move_cell(direction)
  if state.vertical then
    move_field(direction)
    return
  end
  local results = state.current_results
  if not results or not state.table_top_line or not state.current_widths or #state.current_widths == 0 then
    return
  end
  local ranges = cell_byte_ranges()
  local data_start_line = state.table_top_line + table_layout().data_offset
  local row_count = visible_row_count()
  if row_count == 0 then
    return
  end
  local data_end_line = data_start_line + row_count - 1

  local cursor = vim.api.nvim_win_get_cursor(0)
  local line, col = cursor[1], cursor[2]
  if line < data_start_line then
    line = data_start_line
    col = -1
  elseif line > data_end_line then
    line = data_end_line
    col = math.huge
  end

  local col_idx = nil
  for i, range in ipairs(ranges) do
    if col < range.stop then
      col_idx = i
      break
    end
  end
  if col_idx == nil then
    col_idx = #ranges + 1
  end
  if direction > 0 then
    -- When the cursor sits in the gap before a cell, "next" lands on that cell itself.
    local in_gap = ranges[col_idx] ~= nil and col < ranges[col_idx].start
    if not in_gap then
      col_idx = col_idx + 1
    end
    if col_idx > #ranges then
      col_idx = 1
      line = line + 1
      if line > data_end_line then
        line = data_start_line
      end
    end
  else
    col_idx = col_idx - 1
    if col_idx < 1 then
      col_idx = #ranges
      line = line - 1
      if line < data_start_line then
        line = data_end_line
      end
    end
  end
  vim.api.nvim_win_set_cursor(0, { line, ranges[col_idx].start })
end

--- Display a history entry (or the live result when back at the newest)
--- @param entry table|nil
--- @param is_latest boolean|nil
local function display_history_entry(entry, is_latest)
  local History = require("abcql.history")
  local OutputLog = require("abcql.ui.output_log")
  if is_latest then
    if state.live_result then
      UI.display(state.live_result, nil, state.live_display_opts)
      state.output_focus = OutputLog.line_of(state.live_display_opts and state.live_display_opts.history_id)
    end
    return
  end
  if not entry then
    return
  end
  -- The Output tab, when next shown, opens on this entry's statement in the log
  local focus = OutputLog.line_of(entry.id)
  local pos, total = History.get_position()
  local display_opts = {
    query = entry.query,
    history_position = string.format("history %d/%d", pos, total),
    executed_at = entry.timestamp,
    datasource = { name = entry.datasource, adapter = { config = { database = entry.database } } },
  }
  if entry.error then
    UI.display(entry.error, nil, display_opts)
  elseif entry.result then
    UI.display(entry.result, nil, display_opts)
  end
  state.output_focus = focus
end

--- Show the result of the statement under the cursor in the Output tab (from history), in the
--- Result tab; <C-o>/<C-i> continue from it
local function open_logged_result()
  local entry, stmt = require("abcql.ui.output_log").at_line(vim.api.nvim_win_get_cursor(0)[1])
  local id = stmt and stmt.history_id or (entry and not stmt and entry.error_history_id)
  if not id then
    local running = entry and entry.running
    vim.notify(
      running and "abcql: this query is still running" or "abcql: this statement has no saved result",
      vim.log.levels.INFO
    )
    return
  end
  local History = require("abcql.history")
  local found, is_latest = History.go_to(id)
  if not (found or is_latest) then
    vim.notify("abcql: this result is no longer in history", vim.log.levels.INFO)
    return
  end
  display_history_entry(found, is_latest)
  state.output_focus = nil
end

--- Navigate to previous query in history and display it
function UI.history_back()
  local entry = require("abcql.history").go_back()
  display_history_entry(entry, false)
end

--- Navigate to next query in history (toward latest) and display it
function UI.history_forward()
  local entry, is_latest = require("abcql.history").go_forward()
  display_history_entry(entry, is_latest)
end

--- The view of the displayed table result, or nil (with a notice) when there is no table
--- @return abcql.View|nil
local function table_view()
  local results = state.current_results
  if not results or not results.headers or #results.headers == 0 or not state.current_view then
    vim.notify("abcql: no result table to sort or filter", vim.log.levels.INFO)
    return nil
  end
  return state.current_view
end

--- Cycle the sort (asc → desc → off) on the column under the cursor
local function sort_by_cursor_column()
  local view = table_view()
  if not view then
    return
  end
  local col = column_at_cursor()
  if not col then
    vim.notify("abcql: no column under cursor", vim.log.levels.INFO)
    return
  end
  require("abcql.ui.view").cycle_sort(view, col)
  UI.refresh_view()
end

--- Keep (or drop, with exclude) the rows whose column equals the cell under the cursor
--- @param exclude boolean
local function filter_by_cell(exclude)
  local view = table_view()
  if not view then
    return
  end
  local cell = get_cell_at_cursor()
  if not cell then
    vim.notify("abcql: no cell under cursor", vim.log.levels.INFO)
    return
  end
  local View = require("abcql.ui.view")
  View.add_filter(view, View.cell_filter(cell.col_idx, cell.value, exclude))
  UI.refresh_view()
end

--- Prompt for a text filter (`text` or `col:text`)
local function filter_by_text()
  local view = table_view()
  if not view then
    return
  end
  vim.ui.input({ prompt = "Filter (text or column:text): " }, function(input)
    local View = require("abcql.ui.view")
    -- The result may have changed while the prompt was open
    if state.current_view ~= view then
      return
    end
    local filter = View.parse_text_filter(input, state.current_results.headers)
    if filter then
      View.add_filter(view, filter)
      UI.refresh_view()
    end
  end)
end

--- Remove the most recently added filter
local function pop_filter()
  local view = table_view()
  if not view then
    return
  end
  if require("abcql.ui.view").pop_filter(view) then
    UI.refresh_view()
  else
    vim.notify("abcql: no filter to remove", vim.log.levels.INFO)
  end
end

--- Drop all filters and the sort
local function clear_view()
  local view = table_view()
  if not view then
    return
  end
  require("abcql.ui.view").clear(view)
  UI.refresh_view()
end

--- Switch between the grid and the vertical view, keeping the cursor on the same record and column.
--- Without a table on screen (an error, a write) it still sets how the next one is drawn
local function toggle_results_view()
  state.results_view = state.results_view == "vertical" and "grid" or "vertical"
  local results = state.current_results
  if results and results.headers and #results.headers > 0 then
    UI.refresh_view()
  else
    rebuild_results_winbar()
  end
end

--- Jump to the statement the shown result came from (for an error, to where it points) in the
--- editor window
local function go_to_statement()
  local location = (state.display_opts or {}).location
  local spot = state.error_spot
  if state.output_buf and vim.api.nvim_get_current_buf() == state.output_buf then
    -- In the log: the statement under the cursor
    local _, stmt = require("abcql.ui.output_log").at_line(vim.api.nvim_win_get_cursor(0)[1])
    location, spot = stmt and stmt.location, nil
  end
  if not location or not vim.api.nvim_buf_is_valid(location.bufnr) then
    vim.notify("abcql: this result has no statement in an open buffer", vim.log.levels.INFO)
    return
  end
  local win = state.editor_win
  if not (win and vim.api.nvim_win_is_valid(win)) then
    vim.notify("abcql: the editor window is closed", vim.log.levels.INFO)
    return
  end
  if vim.api.nvim_win_get_buf(win) ~= location.bufnr then
    vim.api.nvim_win_set_buf(win, location.bufnr)
  end
  spot = spot or { line = location.line - 1, col = location.col }
  local last = vim.api.nvim_buf_line_count(location.bufnr)
  vim.api.nvim_set_current_win(win)
  pcall(vim.api.nvim_win_set_cursor, win, { math.min(spot.line + 1, last), spot.col })
end

--- Keys of the results window, grouped as the `g?` legend shows them. Each entry is
--- { keys, action, description }; several keys in one entry share the action. Groups marked
--- `output` are bound in the Output tab too (`"only"`: only there), the others only in the Result
--- tab (the table).
--- @type { title: string, output: boolean|"only"|nil, maps: { [1]: string[], [2]: function, [3]: string }[] }[]
local RESULTS_KEYMAPS = {
  {
    title = "Tabs",
    output = true,
    maps = {
      { { "o" }, toggle_results_tab, "switch between Result and Output (the session's query log)" },
    },
  },
  {
    title = "View",
    maps = {
      { { "x" }, toggle_results_view, "switch between the grid and vertical records (one line per field)" },
    },
  },
  {
    title = "Cells",
    maps = {
      { { "K", "<CR>" }, show_cell_popup, "show full cell content and the row a foreign key references (y yanks it)" },
      {
        { "yc" },
        function()
          yank("cell")
        end,
        "yank cell (asks for the export format)",
      },
      {
        { "yr" },
        function()
          yank("row")
        end,
        "yank row (asks for the export format)",
      },
      {
        { "yC" },
        function()
          yank("column")
        end,
        "yank column (asks for the export format; values = a, b, c for IN (...))",
      },
      {
        { "<Tab>" },
        function()
          move_cell(1)
        end,
        "next cell",
      },
      {
        { "<S-Tab>" },
        function()
          move_cell(-1)
        end,
        "previous cell",
      },
      {
        { "]r" },
        function()
          move_record(1)
        end,
        "same column in the next row or record",
      },
      {
        { "[r" },
        function()
          move_record(-1)
        end,
        "same column in the previous row or record",
      },
      { { "gf" }, follow_foreign_key, "follow foreign key (<C-o> goes back)" },
    },
  },
  {
    title = "Sort & filter",
    maps = {
      { { "s" }, sort_by_cursor_column, "sort by column (asc/desc/off)" },
      {
        { "=" },
        function()
          filter_by_cell(false)
        end,
        "keep rows equal to this cell",
      },
      {
        { "!" },
        function()
          filter_by_cell(true)
        end,
        "drop rows equal to this cell",
      },
      { { "f" }, filter_by_text, "filter rows by text (text or col:text)" },
      { { "F" }, pop_filter, "remove last filter" },
      { { "X" }, clear_view, "clear filters and sort" },
    },
  },
  {
    title = "Output log",
    output = "only",
    maps = {
      { { "<CR>" }, open_logged_result, "show the result of the statement under the cursor" },
    },
  },
  {
    title = "History",
    output = true,
    maps = {
      { { "<C-o>", "[h" }, UI.history_back, "previous query in history" },
      { { "<C-i>", "]h" }, UI.history_forward, "next query in history" },
    },
  },
  {
    title = "Query",
    output = true,
    maps = {
      {
        { "gd" },
        go_to_statement,
        "go to the statement in the editor (for an error, where it points; in Output, the one under the cursor)",
      },
      {
        { "<C-c>" },
        function()
          require("abcql.db.query").cancel()
        end,
        "cancel running query",
      },
    },
  },
}

--- Show a floating legend of a panel's keys
--- @param title string Float title
--- @param keymaps table Groups in the RESULTS_KEYMAPS shape
local function show_keys_legend(title, keymaps)
  local lines, marks = {}, {}
  local key_width = 0
  for _, group in ipairs(keymaps) do
    for _, m in ipairs(group.maps) do
      key_width = math.max(key_width, vim.fn.strdisplaywidth(table.concat(m[1], " ")))
    end
  end

  for i, group in ipairs(keymaps) do
    if i > 1 then
      table.insert(lines, "")
    end
    table.insert(lines, " " .. group.title)
    table.insert(marks, { #lines - 1, "AbcqlHeader", 0, -1 })
    for _, m in ipairs(group.maps) do
      local keys = table.concat(m[1], " ")
      local pad = string.rep(" ", key_width - vim.fn.strdisplaywidth(keys))
      table.insert(lines, "   " .. keys .. pad .. "  " .. m[3])
      table.insert(marks, { #lines - 1, "Special", 3, 3 + #keys })
    end
  end
  table.insert(lines, "")
  table.insert(lines, " q / <Esc> / g? close")
  table.insert(marks, { #lines - 1, "AbcqlFooter", 0, -1 })

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  local highlights = require("abcql.ui.highlights")
  for _, mark in ipairs(marks) do
    highlights.add(buf, mark[2], mark[1], mark[3], mark[4])
  end

  local width = 0
  for _, line in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(line))
  end
  width = math.min(width + 1, vim.o.columns - 4)
  local height = math.min(#lines, vim.o.lines - 4)

  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    row = math.floor((vim.o.lines - height) / 2) - 1,
    col = math.floor((vim.o.columns - width) / 2),
    width = width,
    height = height,
    style = "minimal",
    border = "rounded",
    title = title,
    title_pos = "center",
  })

  local function close()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end
  for _, key in ipairs({ "q", "<Esc>", "g?" }) do
    vim.keymap.set("n", key, close, { buffer = buf, nowait = true })
  end
  vim.api.nvim_create_autocmd("WinLeave", { buffer = buf, once = true, callback = close })
end

--- Show a floating legend of the results buffer keys (built from RESULTS_KEYMAPS)
local function show_results_legend()
  show_keys_legend(" abcql results keys ", RESULTS_KEYMAPS)
end

--- Setup keymaps for a results window buffer
--- @param buf number Buffer ID
--- @param output boolean|nil The Output tab's buffer: only the groups marked `output`
local function setup_results_keymaps(buf, output)
  for _, group in ipairs(RESULTS_KEYMAPS) do
    local bound = output and group.output or (not output and group.output ~= "only")
    if bound then
      for _, m in ipairs(group.maps) do
        for _, lhs in ipairs(m[1]) do
          vim.keymap.set("n", lhs, m[2], { buffer = buf, desc = "abcql: " .. m[3] })
        end
      end
    end
  end
  vim.keymap.set("n", "g?", show_results_legend, { buffer = buf, desc = "abcql: show results keys" })
end

--- Create the data source tree buffer
--- @return number buf Buffer ID
local function create_data_source_tree_buffer()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(buf, "[abcql] Data Sources")
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  vim.bo[buf].modifiable = false
  return buf
end

--- Name of the datasource attached to the editor buffer, if any
--- @return string|nil
local function active_datasource_name()
  if not state.editor_buf or not vim.api.nvim_buf_is_valid(state.editor_buf) then
    return nil
  end
  local ds = require("abcql.db").get_active_datasource(state.editor_buf)
  return ds and ds.name or nil
end

--- The database the editor buffer's queries run in: the one a persistent session's USE moved
--- to, else the datasource's own
--- @return string|nil
local function active_database_name()
  if not state.editor_buf or not vim.api.nvim_buf_is_valid(state.editor_buf) then
    return nil
  end
  local ds = require("abcql.db").get_active_datasource(state.editor_buf)
  if not ds then
    return nil
  end
  local session = require("abcql.db.session").state(state.editor_buf)
  if session and type(session.database) == "string" and session.database ~= "" then
    return session.database
  end
  local db = ds.adapter and ds.adapter.config and ds.adapter.config.database
  return (type(db) == "string" and db ~= "") and db or nil
end

--- Refresh the datasource tree display
--- Preserves tree state (expanded nodes and loaded children) across refreshes
--- Only builds a new tree from registry if no tree exists yet
function UI.refresh_tree()
  local buf = state.datasource_tree_buf
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end

  local Tree = require("abcql.ui.tree")
  local root = Tree.get_root()

  if not root then
    local db = require("abcql.db")
    root = Tree.build_from_registry(db.connectionRegistry)
  end

  -- Metadata is right-aligned to the window's text width (re-rendered on WinResized)
  local width
  local win = state.datasource_tree_win
  if win and vim.api.nvim_win_is_valid(win) then
    local info = vim.fn.getwininfo(win)[1]
    width = vim.api.nvim_win_get_width(win) - (info and info.textoff or 0)
  end
  local lines, highlights = Tree.render(root, {
    active_datasource = active_datasource_name(),
    active_database = active_database_name(),
    width = width,
  })

  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  Tree.apply_highlights(buf, highlights)
end

--- Insert text at the cursor position of the editor window
--- @param text string
local function insert_into_editor(text)
  if not UI.is_valid() then
    return
  end
  vim.api.nvim_set_current_win(state.editor_win)
  local cursor = vim.api.nvim_win_get_cursor(state.editor_win)
  local row, col = cursor[1] - 1, cursor[2]
  local line = vim.api.nvim_buf_get_lines(state.editor_buf, row, row + 1, false)[1] or ""
  -- In normal mode the cursor sits on a character; insert after it unless the line is empty.
  local insert_col = (#line == 0) and 0 or math.min(col + 1, #line)
  vim.api.nvim_buf_set_text(state.editor_buf, row, insert_col, row, insert_col, { text })
  vim.api.nvim_win_set_cursor(state.editor_win, { row + 1, insert_col + #text - 1 })
end

--- Tree node under the cursor of the current window
--- @return TreeNode|nil
local function tree_node_at_cursor()
  return require("abcql.ui.tree").get_node_at_line(vim.api.nvim_win_get_cursor(0)[1])
end

--- Run a tree action on the node under the cursor (no-op on a line without one)
--- @param fn fun(node: TreeNode)
--- @return function
local function on_tree_node(fn)
  return function()
    local node = tree_node_at_cursor()
    if node then
      fn(node)
    end
  end
end

--- Put the tree window's cursor on a node's line (no-op when it isn't rendered)
--- @param node TreeNode
local function tree_cursor_to(node)
  local line = require("abcql.ui.tree").get_line_of_node(node)
  if line and state.datasource_tree_win and vim.api.nvim_win_is_valid(state.datasource_tree_win) then
    vim.api.nvim_win_set_cursor(state.datasource_tree_win, { line, 0 })
  end
end

--- `l`: expand a collapsed node; on an expanded one, go to its first child
--- @param node TreeNode
local function tree_open(node)
  local Tree = require("abcql.ui.tree")
  if not Tree.is_expandable(node) then
    return
  end
  if node.expanded then
    if node.children and node.children[1] then
      tree_cursor_to(node.children[1])
    end
    return
  end
  Tree.toggle_node(node, UI.refresh_tree)
end

--- `h`: collapse an expanded node; on a collapsed one or a leaf, go to its parent
--- @param node TreeNode
local function tree_close(node)
  local Tree = require("abcql.ui.tree")
  if node.expanded then
    Tree.toggle_node(node, UI.refresh_tree)
    return
  end
  local parent = Tree.parent_of(node)
  if parent then
    tree_cursor_to(parent)
  end
end

--- Show the structure of the table (or column) under the cursor in a hover float, like `K` on
--- a table name in the editor
local function describe_tree_node()
  local node = tree_node_at_cursor()
  if not node then
    return
  end
  local tree_win = vim.api.nvim_get_current_win()
  require("abcql.ui.tree").describe(node, function(lines, err)
    if err then
      vim.notify("abcql: " .. err, vim.log.levels.INFO)
      return
    end
    -- The schema arrives asynchronously: don't pop up over whatever window has focus now
    if vim.api.nvim_get_current_win() ~= tree_win then
      return
    end
    vim.lsp.util.open_floating_preview(lines, "markdown", { focus_id = "abcql_tree_structure" })
  end)
end

--- Copy a tree node's qualified name, or insert it into the editor
--- @param insert boolean
--- @return function
local function use_tree_name(insert)
  return function()
    local node = tree_node_at_cursor()
    local name = node and require("abcql.ui.tree").qualified_name(node)
    if not name then
      vim.notify("abcql: nothing to " .. (insert and "insert" or "yank") .. " here", vim.log.levels.INFO)
      return
    end
    if insert then
      insert_into_editor(name)
      return
    end
    vim.fn.setreg('"', name)
    vim.fn.setreg("+", name)
    vim.notify("abcql: yanked " .. name, vim.log.levels.INFO)
  end
end

--- Keys of the datasource tree, grouped as its `g?` legend shows them (RESULTS_KEYMAPS' shape)
local TREE_KEYMAPS = {
  {
    title = "Navigate",
    maps = {
      {
        { "<CR>" },
        on_tree_node(function(node)
          require("abcql.ui.tree").toggle_node(node, UI.refresh_tree)
        end),
        "expand/collapse node (children load on first expand)",
      },
      { { "l" }, on_tree_node(tree_open), "expand node, or go to its first child when expanded" },
      { { "h" }, on_tree_node(tree_close), "collapse node, or go to its parent when collapsed" },
      {
        { "f" },
        function()
          require("abcql.ui.tree").filter(function(node)
            UI.refresh_tree()
            tree_cursor_to(node)
          end)
        end,
        "find a loaded table",
      },
    },
  },
  {
    title = "Node",
    maps = {
      { { "K" }, describe_tree_node, "show the structure of the table or column (columns, keys, indexes)" },
      { { "y" }, use_tree_name(false), "yank the qualified name" },
      { { "i" }, use_tree_name(true), "insert the qualified name into the editor" },
      {
        { "b", "<leader>Se" },
        on_tree_node(function(node)
          require("abcql.ui.tree").browse_table_data(node, function() end)
        end),
        "browse table data (SELECT * ... LIMIT)",
      },
    },
  },
  {
    title = "Refresh",
    maps = {
      {
        { "R" },
        on_tree_node(function(node)
          require("abcql.ui.tree").reload_node(node, UI.refresh_tree)
        end),
        "reload the node from the database",
      },
      {
        { "r" },
        function()
          UI.refresh_tree()
        end,
        "redraw",
      },
    },
  },
}

--- Setup keymaps for the datasource tree buffer
--- @param buf number Buffer ID
local function setup_tree_keymaps(buf)
  for _, group in ipairs(TREE_KEYMAPS) do
    for _, m in ipairs(group.maps) do
      for _, lhs in ipairs(m[1]) do
        vim.keymap.set("n", lhs, m[2], { buffer = buf, desc = "abcql: " .. m[3] })
      end
    end
  end
  vim.keymap.set("n", "g?", function()
    show_keys_legend(" abcql tree keys ", TREE_KEYMAPS)
  end, { buffer = buf, desc = "abcql: show tree keys" })
end

--- Sync the sticky header float with the results window's scroll position
local function update_sticky_header()
  local on_result = state.results_tab == "result" and state.results_visible
  if on_result and state.vertical then
    require("abcql.ui.sticky_header").update_record(state.results_win, state.vertical)
    return
  end
  local show = on_result and state.table_top_line
  require("abcql.ui.sticky_header").update(
    show and state.results_win or nil,
    show and state.table_top_line + table_layout().header_offset or nil
  )
end

--- Register the WinClosed autocmd for the results window
local function watch_results_window()
  -- The winbar drops parts to fit the width, and the tree right-aligns its metadata
  vim.api.nvim_create_autocmd("WinResized", {
    group = AUGROUP,
    pattern = "*",
    callback = function()
      for _, win in ipairs(vim.v.event.windows or {}) do
        if win == state.results_win then
          rebuild_results_winbar()
          -- Drawn as long as the screen was wide: only a larger terminal can outgrow it
          local vertical = state.results_tab == "result" and state.vertical
          if vertical and vim.api.nvim_win_get_width(win) > vertical.rule_width then
            UI.refresh_view()
          end
        elseif win == state.datasource_tree_win then
          UI.refresh_tree()
        end
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinScrolled", {
    group = AUGROUP,
    pattern = tostring(state.results_win),
    callback = update_sticky_header,
  })
  vim.api.nvim_create_autocmd("WinClosed", {
    group = AUGROUP,
    pattern = tostring(state.results_win),
    once = true,
    callback = function()
      require("abcql.ui.sticky_header").hide()
      state.results_win = nil
      state.results_visible = false
    end,
  })
end

--- Register the WinClosed autocmd for the tree window
local function watch_tree_window()
  vim.api.nvim_create_autocmd("WinClosed", {
    group = AUGROUP,
    pattern = tostring(state.datasource_tree_win),
    once = true,
    callback = function()
      state.datasource_tree_win = nil
      state.data_source_tree_visible = false
    end,
  })
end

--- Open (or re-open) the results window below the editor
--- @return boolean shown
local function open_results_window()
  if not (state.editor_win and vim.api.nvim_win_is_valid(state.editor_win)) then
    return false
  end
  if not (state.results_buf and vim.api.nvim_buf_is_valid(state.results_buf)) then
    state.results_buf = create_results_buffer()
    setup_results_keymaps(state.results_buf)
  end
  if not (state.output_buf and vim.api.nvim_buf_is_valid(state.output_buf)) then
    state.output_buf = create_output_buffer()
    setup_results_keymaps(state.output_buf, true)
  end

  local current_win = vim.api.nvim_get_current_win()

  vim.api.nvim_set_current_win(state.editor_win)
  vim.cmd("rightbelow split")
  state.results_win = vim.api.nvim_get_current_win()
  -- The split has the editor window's options, i.e. the user's
  state.results_win_options = {}
  for _, name in ipairs({ "linebreak", "breakindent", "breakindentopt", "showbreak", "scrolloff" }) do
    state.results_win_options[name] = vim.wo[state.results_win][name]
  end
  vim.api.nvim_win_set_buf(state.results_win, tab_buf(state.results_tab))
  apply_panel_win_options(state.results_win, { sidescroll = true })
  apply_results_win_options(state.results_win)
  vim.api.nvim_win_set_height(state.results_win, results_height())
  vim.wo[state.results_win].winfixbuf = true
  vim.wo[state.results_win].winbar = state.results_winbar
  vim.wo[state.results_win].winhighlight = require("abcql.ui.highlights").RESULTS_WINHIGHLIGHT
  state.results_visible = true
  watch_results_window()

  if current_win and vim.api.nvim_win_is_valid(current_win) then
    vim.api.nvim_set_current_win(current_win)
  end
  return true
end

--- Open the abcql UI
--- Creates a two-panel layout by default: query editor (top), results (bottom)
--- The data source tree panel can be opened with UI.toggle_tree()
--- The layout uses splits with winfixbuf to prevent buffer mixing
--- @param opts? abcql.UI.LayoutOpts Optional parameters
function UI.open(opts)
  opts = opts or {}

  -- If no editor buffer is provided, check if the current buffer is a SQL file to use instead, or create one
  if nil == opts.editor_buf then
    local current_buf = vim.api.nvim_get_current_buf()
    local is_sql_file = vim.bo[current_buf].filetype == "sql" and vim.bo[current_buf].buftype == ""
    if not is_sql_file then
      vim.ui.select({ "Yes", "No" }, {
        prompt = "abcql UI requires a SQL file buffer. Create one?",
      }, function(choice)
        if choice == "Yes" then
          local scratch_buf = create_editor_buffer()
          UI.open({ editor_buf = scratch_buf, editor_buf_owned = true })
        end
      end)

      return
    end

    UI.open({ editor_buf = current_buf, editor_buf_owned = false })
    return
  end

  -- If the UI is already open, focus the editor window instead of re-creating
  if UI.is_valid() then
    vim.api.nvim_set_current_win(state.editor_win)
    return
  end

  -- Set editor buffer based on provided buffer
  if opts.editor_buf ~= nil and vim.api.nvim_buf_is_valid(opts.editor_buf) then
    state.editor_buf = opts.editor_buf
    state.owned_editor_buf = opts.editor_buf_owned == true and opts.editor_buf or nil
  else
    vim.notify("abcql UI is missing the query editor", vim.log.levels.ERROR)
    return
  end

  state.results_buf = create_results_buffer()
  state.output_buf = create_output_buffer()
  state.datasource_tree_buf = create_data_source_tree_buffer()

  setup_results_keymaps(state.results_buf)
  setup_results_keymaps(state.output_buf, true)
  setup_tree_keymaps(state.datasource_tree_buf)

  -- Register display callback to break circular dependency (tree -> ui)
  require("abcql.ui.tree").set_display_fn(function(results, title, display_opts)
    UI.display(results, title, display_opts)
  end)
  require("abcql.ui.tree").set_redraw_fn(UI.refresh_tree)

  UI.refresh_tree()

  -- Create the window layout
  -- Layout structure:
  --   +---------------------------+
  --   | Query Editor              |
  --   +---------------------------+
  --   | Query Results             |
  --   +---------------------------+

  -- The current window will become the editor window
  -- Don't hijack floating windows — create a new normal window first
  local cur_win = vim.api.nvim_get_current_win()
  local win_config = vim.api.nvim_win_get_config(cur_win)
  if win_config.relative and win_config.relative ~= "" then
    vim.cmd("enew")
    cur_win = vim.api.nvim_get_current_win()
  end

  state.editor_win = cur_win
  vim.api.nvim_win_set_buf(state.editor_win, state.editor_buf)

  state.results_tab = "result"
  update_results_winbar({}, { note = { { "no query yet", "AbcqlFooter" } } })
  open_results_window()

  -- Return focus to the editor window
  vim.api.nvim_set_current_win(state.editor_win)

  -- Initialize visibility state
  state.data_source_tree_visible = false

  -- Register WinClosed autocmds to sync state when windows are closed externally
  vim.api.nvim_create_autocmd("WinClosed", {
    group = AUGROUP,
    pattern = tostring(state.editor_win),
    once = true,
    callback = function()
      -- Editor is the anchor — tear down the entire layout
      state.editor_win = nil
      UI.close()
    end,
  })

  -- BufEnter guard: redirect foreign buffers away from results/tree windows
  vim.api.nvim_create_autocmd("BufEnter", {
    group = AUGROUP,
    callback = function(args)
      local win = vim.api.nvim_get_current_win()
      local buf = args.buf

      local function redirect(panel_win, panel_buf)
        vim.schedule(function()
          if
            panel_win
            and vim.api.nvim_win_is_valid(panel_win)
            and panel_buf
            and vim.api.nvim_buf_is_valid(panel_buf)
          then
            vim.api.nvim_win_set_buf(panel_win, panel_buf)
          end
          -- Redirect the intruding buffer to the editor window
          if state.editor_win and vim.api.nvim_win_is_valid(state.editor_win) and vim.api.nvim_buf_is_valid(buf) then
            vim.api.nvim_win_set_buf(state.editor_win, buf)
            vim.api.nvim_set_current_win(state.editor_win)
          end
        end)
      end

      if win == state.results_win and buf ~= state.results_buf and buf ~= state.output_buf then
        redirect(state.results_win, tab_buf(state.results_tab))
      elseif win == state.datasource_tree_win and buf ~= state.datasource_tree_buf then
        redirect(state.datasource_tree_win, state.datasource_tree_buf)
      end
    end,
  })

  -- The editor is whichever buffer the editor window shows: follow it (another SQL file opened
  -- there, :b back to the console) and re-mark the tree's active datasource for it
  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = AUGROUP,
    callback = function()
      local win = state.editor_win
      if not win or not vim.api.nvim_win_is_valid(win) then
        return
      end
      local buf = vim.api.nvim_win_get_buf(win)
      if
        buf == state.editor_buf
        or buf == state.results_buf
        or buf == state.output_buf
        or buf == state.datasource_tree_buf
      then
        return
      end
      state.editor_buf = buf
      UI.refresh_tree()
    end,
  })

  -- Keep the tree's "active datasource" marker in sync with the editor buffer
  vim.api.nvim_create_autocmd("User", {
    group = AUGROUP,
    -- a session's USE changes the active database
    pattern = { "AbcqlDatasourceAttached", "AbcqlSessionChanged" },
    callback = function()
      UI.refresh_tree()
    end,
  })
  -- A write's "transaction open" line follows the session (commit, rollback)
  vim.api.nvim_create_autocmd("User", {
    group = AUGROUP,
    pattern = "AbcqlSessionChanged",
    callback = function()
      UI.refresh_write()
    end,
  })
end

--- Stop the running indicator timer, if any
local function stop_running_timer()
  if state.running_timer then
    state.running_timer:stop()
    state.running_timer:close()
    state.running_timer = nil
  end
end

--- Close the ABCQL UI
--- Closes all abcql windows. Keeps externally owned editor buffers, and
--- deletes the editor buffer only when abcql created a temporary one.
function UI.close()
  -- Clear all UI autocmds first to prevent re-entrant callbacks
  vim.api.nvim_clear_autocmds({ group = AUGROUP })
  stop_running_timer()

  -- Disable winfix options on close to prevent issues with buffers not related to the plugin
  if state.results_win and vim.api.nvim_win_is_valid(state.results_win) then
    vim.wo[state.results_win].winfixbuf = false
  end
  if state.datasource_tree_win and vim.api.nvim_win_is_valid(state.datasource_tree_win) then
    vim.wo[state.datasource_tree_win].winfixbuf = false
    vim.wo[state.datasource_tree_win].winfixwidth = false
  end

  -- Close abcql side windows first
  if state.results_win and vim.api.nvim_win_is_valid(state.results_win) then
    vim.api.nvim_win_close(state.results_win, false)
  end

  if state.datasource_tree_win and vim.api.nvim_win_is_valid(state.datasource_tree_win) then
    vim.api.nvim_win_close(state.datasource_tree_win, false)
  end

  -- Editor ownership semantics:
  -- - Keep existing user buffers (opened before abcql)
  -- - Delete only temporary editor buffers created by abcql itself
  if state.owned_editor_buf and vim.api.nvim_buf_is_valid(state.owned_editor_buf) then
    vim.api.nvim_buf_delete(state.owned_editor_buf, { force = true })
  end

  if state.results_buf and vim.api.nvim_buf_is_valid(state.results_buf) then
    vim.api.nvim_buf_delete(state.results_buf, { force = true })
  end

  if state.output_buf and vim.api.nvim_buf_is_valid(state.output_buf) then
    vim.api.nvim_buf_delete(state.output_buf, { force = true })
  end

  if state.datasource_tree_buf and vim.api.nvim_buf_is_valid(state.datasource_tree_buf) then
    vim.api.nvim_buf_delete(state.datasource_tree_buf, { force = true })
  end

  -- Reset state
  state.editor_buf = nil
  state.owned_editor_buf = nil
  state.results_buf = nil
  state.output_buf = nil
  state.results_tab = "result"
  state.datasource_tree_buf = nil
  state.editor_win = nil
  state.results_win = nil
  state.datasource_tree_win = nil
  state.results_visible = false
  state.data_source_tree_visible = false
  state.current_results = nil
  state.current_widths = nil
  state.table_top_line = nil
  state.results_view = "grid"
  state.vertical = nil
  state.results_winbar = ""
  state.winbar_args = nil
end

--- Make sure the results window is visible (re-opening it if it was toggled off)
--- @return boolean visible
function UI.show_results()
  if not UI.is_valid() then
    return false
  end
  if state.results_win and vim.api.nvim_win_is_valid(state.results_win) then
    return true
  end
  return open_results_window()
end

--- Toggle visibility of the query results panel
--- If visible, closes the window but keeps the buffer
--- If hidden, recreates the window in the correct position
function UI.toggle_results()
  if not UI.is_valid() then
    vim.notify("abcql UI is not open", vim.log.levels.WARN)
    return
  end

  if state.results_win and vim.api.nvim_win_is_valid(state.results_win) then
    -- Hide the results panel
    vim.api.nvim_win_close(state.results_win, false)
    state.results_win = nil
    state.results_visible = false
  else
    open_results_window()
  end
end

--- Open the tree window to the right of the editor
local function open_tree_window()
  if not (state.editor_win and vim.api.nvim_win_is_valid(state.editor_win)) then
    return
  end
  if not (state.datasource_tree_buf and vim.api.nvim_buf_is_valid(state.datasource_tree_buf)) then
    state.datasource_tree_buf = create_data_source_tree_buffer()
    setup_tree_keymaps(state.datasource_tree_buf)
  end

  local current_win = vim.api.nvim_get_current_win()

  vim.api.nvim_set_current_win(state.editor_win)
  vim.cmd("vertical rightbelow split")
  state.datasource_tree_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(state.datasource_tree_win, state.datasource_tree_buf)
  vim.api.nvim_win_set_width(state.datasource_tree_win, tree_width())
  apply_panel_win_options(state.datasource_tree_win)
  vim.wo[state.datasource_tree_win].winfixbuf = true
  vim.wo[state.datasource_tree_win].winfixwidth = true
  vim.wo[state.datasource_tree_win].winbar = "%#AbcqlWinbarLabel# data sources %*" .. KEYS_HINT
  state.data_source_tree_visible = true
  watch_tree_window()

  UI.refresh_tree()

  -- Auto-expand the datasource attached to the editor buffer (and its DSN database)
  local Tree = require("abcql.ui.tree")
  local ds_name = active_datasource_name()
  if ds_name then
    Tree.expand_datasource(ds_name, UI.refresh_tree)
  end

  if current_win and vim.api.nvim_win_is_valid(current_win) then
    vim.api.nvim_set_current_win(current_win)
  end
end

--- Toggle visibility of the data source tree panel
--- If visible, closes the window but keeps the buffer
--- If hidden, recreates the window in the correct position
function UI.toggle_tree()
  if not UI.is_valid() then
    vim.notify("abcql UI is not open", vim.log.levels.WARN)
    return
  end

  if state.datasource_tree_win and vim.api.nvim_win_is_valid(state.datasource_tree_win) then
    vim.api.nvim_win_close(state.datasource_tree_win, false)
    state.datasource_tree_win = nil
    state.data_source_tree_visible = false
  else
    open_tree_window()
  end
end

--- Format duration in milliseconds to a human-readable string
--- @param duration_ms number Duration in milliseconds
--- @return string Formatted duration (e.g., "1.23s", "456ms")
local function format_duration(duration_ms)
  if duration_ms >= 1000 then
    return string.format("%.2fs", duration_ms / 1000)
  else
    return string.format("%dms", math.floor(duration_ms))
  end
end

--- Set the results winbar for a result's outcome (the Output tab logs runs on its own,
--- abcql.ui.output_log)
--- @param opts abcql.UI.DisplayOpts
--- @param bar abcql.ui.ResultsBar
local function show_outcome(opts, bar)
  update_results_winbar(opts, bar)
end

--- Plain-text summary of the result on screen, as its winbar shows it: "1 row • 12ms",
--- "2/3 • ≈ name = 'b'" (nil before the first result)
--- @return string|nil
function UI.summary()
  return state.winbar_args and bar_summary(state.winbar_args[2]) or nil
end

--- Namespace of the dimming over the previous result while a query runs
local STALE_NS = vim.api.nvim_create_namespace("abcql_results_stale")

--- "just now", "40s ago", "2 min ago", "3 h ago", or the date
--- @param time integer|nil os.time() of the event
--- @return string|nil
local function time_ago(time)
  if not time then
    return nil
  end
  local seconds = os.time() - time
  if seconds < 5 then
    return "just now"
  elseif seconds < 60 then
    return string.format("%ds ago", seconds)
  elseif seconds < 3600 then
    return string.format("%d min ago", math.floor(seconds / 60))
  elseif seconds < 86400 then
    return string.format("%d h ago", math.floor(seconds / 3600))
  end
  return os.date("%Y-%m-%d", time)
end

--- What the results buffer shows now, for the label over it while a query runs:
--- "previous result · 10 rows · 2 min ago" (nil when nothing was shown yet)
--- @return string|nil
local function stale_label()
  local opts = state.display_opts
  if not opts then
    return nil
  end
  local parts = { "previous result" }
  local results = state.current_results
  if results == nil then
    parts[1] = "previous error"
  elseif results.query_type == "write" then
    table.insert(parts, require("abcql.ui.format").format_number(results.affected_rows or 0) .. " affected")
  else
    local count = #(results.rows or {})
    table.insert(parts, require("abcql.ui.format").format_number(count) .. (count == 1 and " row" or " rows"))
  end
  table.insert(parts, time_ago(opts.executed_at))
  return table.concat(parts, " · ")
end

--- Dim everything in the results buffer (the previous result) until the next render
--- @param buf number
local function dim_results(buf)
  vim.api.nvim_buf_clear_namespace(buf, STALE_NS, 0, -1)
  local count = vim.api.nvim_buf_line_count(buf)
  -- Above the table's own highlights (priority 100), so the whole result greys out
  pcall(vim.api.nvim_buf_set_extmark, buf, STALE_NS, 0, 0, {
    end_row = count,
    end_col = 0,
    hl_group = "AbcqlStale",
    hl_eol = true,
    priority = 200,
  })
end

--- Show the running indicator: a "⟳ running 3.2s" chip in the results winbar with the cancel
--- key, and the previous result dimmed under it (labelled on the right of the winbar)
--- @param query string
--- @param datasource Datasource
function UI.set_running(query, datasource)
  if not UI.is_valid() then
    UI.open()
  end
  UI.show_results()
  stop_running_timer()

  local label = stale_label()
  if label and state.results_buf and vim.api.nvim_buf_is_valid(state.results_buf) then
    dim_results(state.results_buf)
  end

  local started = vim.uv.hrtime()
  local opts = { query = query, datasource = datasource }
  local function refresh()
    local elapsed = (vim.uv.hrtime() - started) / 1e6
    update_results_winbar(opts, {
      status = "running",
      main = { { "running " .. format_duration(elapsed), "AbcqlRunning" } },
      stale = label and { label, "AbcqlHint" } or nil,
      note = { { "<C-c>", "AbcqlHintKey" }, { " cancel", "AbcqlHint" } },
    })
    vim.cmd("redrawstatus")
  end
  refresh()

  state.running_timer = vim.uv.new_timer()
  state.running_timer:start(250, 250, vim.schedule_wrap(refresh))
end

--- Remove the running indicator (the next display() call sets the final winbar)
function UI.clear_running()
  stop_running_timer()
end

--- Write lines to the results buffer and reset the view to the top-left
--- @param buf number
--- @param lines string[]
--- @param keep_position boolean|nil Leave the cursor/scroll position alone (re-rendering the same result)
local function set_results_lines(buf, lines, keep_position)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  if not keep_position and state.results_win and vim.api.nvim_win_is_valid(state.results_win) then
    vim.api.nvim_win_set_cursor(state.results_win, { 1, 0 })
    vim.api.nvim_win_call(state.results_win, function()
      vim.cmd("normal! zt0")
    end)
  end
end

--- Right-align columns whose every non-NULL loaded value is a number
--- @param rows table[] All loaded rows (not just the visible ones, so filtering doesn't move columns)
--- @param count number Column count
--- @return ("left"|"right")[]
local function numeric_alignment(rows, count)
  local Nulls = require("abcql.db.nulls")
  local is_number = require("abcql.ui.highlights").is_number
  local aligns = {}
  for i = 1, count do
    local numeric, seen = true, false
    for _, row in ipairs(rows) do
      local cell = row[i]
      if not Nulls.is_null(cell) then
        seen = true
        if not is_number(Nulls.text(cell)) then
          numeric = false
          break
        end
      end
    end
    aligns[i] = (numeric and seen) and "right" or "left"
  end
  return aligns
end

--- Word-wrap a message to `width` display columns (a word longer than that keeps its own line)
--- @param text string
--- @param width number
--- @return string[]
local function wrap_text(text, width)
  local out = {}
  for _, line in ipairs(vim.split(text, "\n")) do
    if vim.fn.strdisplaywidth(line) <= width then
      table.insert(out, line)
    else
      local current = ""
      for word in line:gmatch("%S+") do
        if current == "" then
          current = word
        elseif vim.fn.strdisplaywidth(current) + 1 + vim.fn.strdisplaywidth(word) <= width then
          current = current .. " " .. word
        else
          table.insert(out, current)
          current = word
        end
      end
      if current ~= "" then
        table.insert(out, current)
      end
    end
  end
  return out
end

--- Lines with highlights for the results buffer: each line a list of { text, group } parts
---@alias abcql.ui.RichLine { [1]: string, [2]: string|nil }[]

--- Write rich lines to the results buffer, with their highlights
--- @param buf number
--- @param rich abcql.ui.RichLine[]
local function set_rich_lines(buf, rich)
  local lines, marks = {}, {}
  for i, parts in ipairs(rich) do
    local text = ""
    for _, part in ipairs(parts) do
      if part[2] then
        table.insert(marks, { i - 1, part[2], #text, #text + #part[1] })
      end
      text = text .. part[1]
    end
    lines[i] = text
  end
  set_results_lines(buf, lines)
  local highlights = require("abcql.ui.highlights")
  for _, m in ipairs(marks) do
    highlights.add(buf, m[2], m[1], m[3], m[4])
  end
end

--- Key hints line: " gd go to statement · o Output (query log) · <C-o> previous result"
--- @param hints { [1]: string, [2]: string }[] Key and what it does
--- @return abcql.ui.RichLine
local function hint_line(hints)
  local parts = { { " " } }
  for i, h in ipairs(hints) do
    if i > 1 then
      table.insert(parts, { " · ", "AbcqlHint" })
    end
    table.insert(parts, { h[1], "AbcqlHintKey" })
    table.insert(parts, { " " .. h[2], "AbcqlHint" })
  end
  return parts
end

--- Where an error points in the editor: the 0-based buffer line and byte column, the bytes it
--- covers, and whether that is the error's own position (else it is where the statement starts)
--- @param location abcql.UI.Location
--- @param message string
--- @return { line: number, col: number, length: number, exact: boolean }
local function error_position(location, message)
  local spot = require("abcql.db.errors").locate(message, location.text)
  if not spot then
    return { line = location.line - 1, col = location.col, length = 1, exact = false }
  end
  return {
    line = location.line - 1 + spot.line,
    col = (spot.line == 0 and location.col or 0) + spot.col,
    length = spot.length,
    exact = true,
  }
end

--- Render an error: its message as one bold line, where it points in the editor with the
--- source line (and a caret under the spot, when the message says where), then the keys
--- @param buf number
--- @param err string
--- @param opts abcql.UI.DisplayOpts
local function render_error(buf, err, opts)
  local parsed = require("abcql.db.errors").parse(err)
  local width = math.max((results_width() or 80) - 2, 40)
  local message_lines = wrap_text(parsed.message, width)

  local rich = { {} }
  for i, line in ipairs(message_lines) do
    table.insert(rich, { { " " .. line, i == 1 and "AbcqlErrorTitle" or "AbcqlError" } })
  end

  local location = opts.location
  local hints = {}
  if location and vim.api.nvim_buf_is_valid(location.bufnr) then
    local pos = error_position(location, parsed.message)
    local source = vim.api.nvim_buf_get_lines(location.bufnr, pos.line, pos.line + 1, false)[1]
    if source then
      local name = vim.api.nvim_buf_get_name(location.bufnr)
      name = name ~= "" and vim.fn.fnamemodify(name, ":~:.") or "[No Name]"
      local where = string.format(" %s:%d:%d   ", name, pos.line + 1, pos.col + 1)
      -- The source line without its indentation, so the caret stays near the location
      local indent = #source:match("^%s*")
      local shown = source:sub(indent + 1)
      table.insert(rich, {})
      table.insert(rich, { { where, "AbcqlHint" }, { shown } })
      if pos.exact and pos.col >= indent then
        local before = vim.fn.strdisplaywidth(where) + vim.fn.strdisplaywidth(source:sub(indent + 1, pos.col))
        local span = math.max(vim.fn.strdisplaywidth(source:sub(pos.col + 1, pos.col + pos.length)), 1)
        table.insert(rich, { { string.rep(" ", before) }, { string.rep("^", span), "AbcqlError" } })
      end
      state.error_spot = { line = pos.line, col = pos.col }
      require("abcql.ui.status").error_at(
        location.bufnr,
        pos.line,
        pos.col,
        math.min(pos.col + pos.length, #source),
        parsed.message
      )
      table.insert(hints, { "gd", "go to statement" })
    end
  end
  table.insert(hints, { "o", "Output (query log)" })
  table.insert(hints, { "<C-o>", "previous result" })
  table.insert(rich, {})
  table.insert(rich, hint_line(hints))

  set_rich_lines(buf, rich)
  local chip = parsed.code
      and string.format("Error %d%s", parsed.code, parsed.sqlstate and (" (" .. parsed.sqlstate .. ")") or "")
    or "error"
  show_outcome(opts, { status = "error", main = { { chip, "AbcqlError" } } })
end

--- Glyph and group of a warning, by its level (Note, Warning, Error)
local WARNING_GLYPHS = {
  Note = { "ℹ", "AbcqlHint" },
  Error = { "✗", "AbcqlError" },
}

--- Render a write's outcome: the affected count, each warning on its own line, and (in a
--- persistent session) whether a transaction is open
--- @param buf number
--- @param results QueryResult
--- @param opts abcql.UI.DisplayOpts
local function render_write(buf, results, opts)
  local format = require("abcql.ui.format")
  local affected = results.affected_rows or 0
  local rich = { {} }

  local title = {
    {
      " " .. format.format_number(affected) .. (affected == 1 and " row" or " rows") .. " affected",
      "AbcqlSuccessTitle",
    },
  }
  local matched, changed = results.matched_rows or 0, results.changed_rows or 0
  if matched > 0 and (matched ~= affected or changed ~= affected) then
    local counts =
      string.format("  %s matched · %s changed", format.format_number(matched), format.format_number(changed))
    table.insert(title, { counts, "AbcqlHint" })
  end
  table.insert(rich, title)

  local warnings = results.warnings or 0
  local list = type(results.warning_list) == "table" and results.warning_list or {}
  if #list > 0 then
    table.insert(rich, {})
  end
  for _, w in ipairs(list) do
    local glyph = WARNING_GLYPHS[w.level] or { "⚠", "AbcqlWarning" }
    table.insert(rich, {
      { " " .. glyph[1] .. " " .. tostring(w.code or ""), glyph[2] },
      { "  " .. tostring(w.message or ""), "AbcqlHint" },
    })
  end
  if warnings > #list and #list > 0 then
    table.insert(rich, { { string.format("   … and %d more", warnings - #list), "AbcqlHint" } })
  end

  -- Only for the live result: a replayed one says nothing about the session now
  local bufnr = opts.location and opts.location.bufnr or state.editor_buf
  if not opts.history_position and opts.datasource and bufnr then
    local ok, open = pcall(require("abcql.db.session").in_transaction, bufnr, opts.datasource)
    if ok and open then
      table.insert(rich, {})
      table.insert(rich, {
        { " " },
        { "●", "AbcqlWarning" },
        { " transaction open — ", "AbcqlHint" },
        { ":AbcqlTransactionCommit", "AbcqlHintKey" },
        { " / ", "AbcqlHint" },
        { ":AbcqlTransactionRollback", "AbcqlHintKey" },
      })
    end
  end

  set_rich_lines(buf, rich)
  local duration = results.duration_ms and format_duration(results.duration_ms) or nil
  local chips = {}
  if warnings > 0 then
    table.insert(chips, {
      glyph = "⚠",
      glyph_group = "AbcqlWarning",
      text = format.format_number(warnings) .. (warnings == 1 and " warning" or " warnings"),
    })
  end
  show_outcome(opts, {
    status = "ok",
    main = { { format.format_number(affected) .. " affected", "AbcqlSuccess" } },
    chips = chips,
    duration = duration and { duration, "AbcqlDuration" } or nil,
  })
end

--- Lay out a result table as the grid, setting its geometry (current_widths, current_layout,
--- table_top_line)
--- @param results QueryResult
--- @param rows table[] The visible rows
--- @param marks abcql.ui.HeaderMarks
--- @param empty_message string Shown in place of the rows when there are none
--- @return string[] lines
--- @return string gutter Blank space over the row numbers
--- @return fun(buf: number) highlight Highlights the lines once they are in the buffer
local function grid_table(results, rows, marks, empty_message)
  local format = require("abcql.ui.format")
  local all_rows = results.rows or {}
  -- The sort indicator is part of the header text, so the widths account for it
  local header_labels = require("abcql.ui.view").header_labels(results.headers, state.current_view)
  -- Widths come from every loaded row, so the layout doesn't jump while filtering
  local widths = format.calculate_column_widths(header_labels, all_rows, ui_config().cell_max_width)

  local layout = format.layout(ui_config().table_style)
  if ui_config().row_numbers then
    -- As wide as the loaded row count, so filtering doesn't shift the columns
    layout = format.with_gutter(layout, #tostring(math.max(#all_rows, 1)))
  end
  local aligns = numeric_alignment(all_rows, #widths)

  -- Store geometry for cell detection (used by the K popup and cell motions)
  state.current_widths = widths
  state.current_layout = layout
  state.table_top_line = 1

  local lines = {}
  local gutter = format.gutter_blank(layout)
  if layout.boxed then
    table.insert(lines, gutter .. format.create_top_border(widths))
  end
  table.insert(lines, format.format_row(header_labels, widths, layout, aligns))
  table.insert(lines, format.create_header_rule(widths, layout))

  if #rows == 0 then
    if layout.boxed then
      local inner_width = format.table_width(widths, layout) - #gutter - 2
      table.insert(
        lines,
        gutter .. format.border.vertical .. format.pad_right(empty_message, inner_width) .. format.border.vertical
      )
    else
      table.insert(lines, empty_message)
    end
  else
    for i, row in ipairs(rows) do
      table.insert(lines, format.format_row(row, widths, layout, aligns, i))
    end
  end
  if layout.boxed then
    table.insert(lines, gutter .. format.create_bottom_border(widths))
  end

  return lines,
    gutter,
    function(buf)
      local shown = { headers = header_labels, rows = rows }
      require("abcql.ui.highlights").apply_highlights(buf, shown, state.table_top_line - 1, widths, layout, marks)
    end
end

--- Lay out a result table as vertical records, setting state.vertical. Same contract as grid_table
--- @param results QueryResult
--- @param rows table[]
--- @param marks abcql.ui.HeaderMarks
--- @param empty_message string
--- @return string[] lines
--- @return string gutter
--- @return fun(buf: number) highlight
local function vertical_table(results, rows, marks, empty_message)
  local Vertical = require("abcql.ui.vertical")
  local names = Vertical.short_names(results.headers)
  local labels = require("abcql.ui.view").header_labels(names, state.current_view)
  local layout = Vertical.layout(labels, #rows, #(results.rows or {}))
  state.vertical = layout

  local lines = #rows > 0 and Vertical.lines(layout, rows) or { empty_message }
  return lines,
    string.rep(" ", layout.gutter),
    function(buf)
      Vertical.highlight(buf, layout, lines, rows, marks)
    end
end

--- Render a result (or error string) into the results buffer, through state.current_view for tables
--- and in the view chosen by state.results_view. Updates the table geometry (current_widths,
--- table_top_line or vertical, and visible_rows) but not which result is current.
--- @param buf number
--- @param results QueryResult|string
--- @param opts abcql.UI.DisplayOpts
--- @param keep_position boolean|nil Keep the cursor/scroll position (re-rendering the same result)
local function render(buf, results, opts, keep_position)
  -- Clear previous highlights
  local highlights = require("abcql.ui.highlights")
  highlights.clear(buf)

  vim.api.nvim_buf_clear_namespace(buf, STALE_NS, 0, -1)
  state.error_spot = nil
  state.table_top_line = nil
  state.current_layout = nil
  state.current_widths = nil
  state.vertical = nil
  state.visible_rows = nil
  require("abcql.ui.sticky_header").hide()
  local win = state.results_win
  local has_win = win ~= nil and vim.api.nvim_win_is_valid(win)
  if has_win then
    apply_results_win_options(win)
  end

  -- Handle error messages (when results is a string)
  if type(results) == "string" then
    render_error(buf, results, opts)
    return
  end

  -- Handle write queries (INSERT, UPDATE, DELETE)
  if results.query_type == "write" then
    render_write(buf, results, opts)
    return
  end

  -- A statement without a result set (COMMIT, SET, USE, DDL): it ran, there is nothing to show
  if not results.headers or #results.headers == 0 then
    set_rich_lines(buf, {
      {},
      { { " OK", "AbcqlSuccessTitle" }, { "  the statement returned no result set", "AbcqlHint" } },
      {},
      hint_line({ { "o", "Output (query log)" }, { "<C-o>", "previous result" } }),
    })
    local duration = results.duration_ms and format_duration(results.duration_ms) or nil
    show_outcome(opts, {
      status = "ok",
      main = { { "OK", "AbcqlSuccess" } },
      duration = duration and { duration, "AbcqlDuration" } or nil,
    })
    return
  end

  local format = require("abcql.ui.format")
  local View = require("abcql.ui.view")
  local all_rows = results.rows or {}
  local view = state.current_view
  local visible = View.compute(results, view)
  local rows = View.rows(results, visible)
  local message = #all_rows == 0 and " No rows returned" or " No rows match the filter"
  if results.rows_omitted then
    message = " Rows not saved in history"
  end
  state.visible_rows = visible
  local draw = state.results_view == "vertical" and vertical_table or grid_table
  local lines, gutter, highlight = draw(results, rows, View.header_marks(view), message)
  if state.vertical and has_win then
    apply_results_win_options(win)
  end

  -- Status chip: "1,000 rows", or "12/1,000" when a filter hides rows
  local filtered = view ~= nil and #view.filters > 0
  local main
  if results.rows_omitted then
    main = {
      { format.format_number(results.row_count or 0), "AbcqlRowCount" },
      { " rows (not saved in history)", "AbcqlFooter" },
    }
  elseif filtered then
    main =
      { { format.format_number(#rows), "AbcqlRowCount" }, { "/" .. format.format_number(#all_rows), "AbcqlFooter" } }
  else
    main =
      { { format.format_number(#all_rows), "AbcqlRowCount" }, { #all_rows == 1 and " row" or " rows", "AbcqlFooter" } }
  end
  if results.truncated then
    table.insert(main, { " (max_rows limit)", "AbcqlTruncated" })
  end
  local chips = {}
  for _, c in ipairs(View.chips(view, results.headers)) do
    c.glyph_group = c.kind == "filter" and "AbcqlFilterMark" or "AbcqlHeaderSorted"
    table.insert(chips, c)
  end
  -- The statement was sent with an added LIMIT: at that count the result may be partial.
  local limit_hit = results.auto_limit ~= nil and #all_rows >= results.auto_limit
  local bar = {
    status = "ok",
    main = main,
    chips = chips,
    limit = results.auto_limit and { "auto LIMIT", limit_hit and "AbcqlTruncated" or "AbcqlFooter" } or nil,
    duration = results.duration_ms and { format_duration(results.duration_ms), "AbcqlDuration" } or nil,
  }

  set_results_lines(buf, lines, keep_position)
  update_sticky_header()

  -- Apply syntax highlighting
  highlight(buf)
  -- The space under a filtered table says how many rows the filter hides, and how to undo it
  local hidden = #all_rows - #rows
  if filtered and hidden > 0 then
    local hint = {
      {
        gutter
          .. " "
          .. format.format_number(hidden)
          .. (hidden == 1 and " row" or " rows")
          .. " hidden by the filter · ",
        "AbcqlHint",
      },
      { "F", "AbcqlHintKey" },
      { " drop the last · ", "AbcqlHint" },
      { "X", "AbcqlHintKey" },
      { " clear all", "AbcqlHint" },
    }
    highlights.add_virtual_lines(buf, #lines - 1, { { { "", "AbcqlHint" } }, hint })
  end

  show_outcome(opts, bar)
end

--- Display query results or errors in the results buffer
--- @param results QueryResult|string Results object with columns, rows, and optional metadata, or error message string
--- @param results_title string? Optional buffer name override (kept for backwards compatibility)
--- @param opts abcql.UI.DisplayOpts? Display options: query for the Output tab, datasource for the winbar
function UI.display(results, results_title, opts)
  opts = opts or {}
  stop_running_timer()

  if not UI.is_valid() then
    UI.open()
    if not UI.is_valid() then
      -- The user declined to create an editor buffer; nothing to draw into.
      return
    end
  end
  UI.show_results()

  local buf = state.results_buf
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  if results_title ~= nil then
    pcall(vim.api.nvim_buf_set_name, buf, results_title)
  end

  -- A new result is shown in the Result tab
  opts = vim.tbl_extend("keep", opts, { executed_at = os.time() })
  show_results_tab("result")

  -- Store current results for export (only if not an error string); a new result starts with
  -- no sort or filter

  if type(results) == "table" then
    -- Results that didn't come through Query (abcql.db.nulls): the "NULL" text is SQL NULL
    state.current_results = require("abcql.db.nulls").ensure(results)
    state.current_view = require("abcql.ui.view").new()
  else
    state.current_results = nil
    state.current_view = nil
  end
  -- A live result (not one replayed from history) becomes the newest history position
  if not opts.history_position then
    state.live_result = results
    state.live_display_opts = opts
    state.output_focus = nil
    require("abcql.history").set_live(opts.history_id)
  end
  state.display_opts = opts

  render(buf, results, opts)
end

--- Re-render a live write result (its "transaction open" line), unless a query is running
function UI.refresh_write()
  local results = state.current_results
  local opts = state.display_opts
  if state.running_timer or not (results and opts) or results.query_type ~= "write" or opts.history_position then
    return
  end
  if state.results_buf and vim.api.nvim_buf_is_valid(state.results_buf) then
    render(state.results_buf, results, opts)
  end
end

--- Put the cursor back after a re-render. The grid keeps the cursor's line. A vertical result keeps
--- its record and field (their lines move when the field names change width or the view does), and so
--- does a switch between the two views.
--- @param win number
--- @param saved table winsaveview() before the re-render
--- @param was_vertical boolean
--- @param index number|nil Row (index into visible_rows) the cursor was on
--- @param col_idx number|nil Column it was on
local function restore_cursor(win, saved, was_vertical, index, col_idx)
  local last = vim.api.nvim_buf_line_count(state.results_buf)
  local view = { topline = saved.topline, leftcol = saved.leftcol }
  local line, col = math.min(saved.lnum, last), 0

  if state.vertical then
    local Vertical = require("abcql.ui.vertical")
    local records = state.vertical.records
    if records == 0 then
      line, view = 1, { topline = 1 }
    else
      local record = math.max(1, math.min(index or 1, records))
      if not was_vertical then
        -- From the gutter or the header: a field, since a cursor on the record line would scroll the
        -- line above it into view
        col_idx = col_idx or 1
      end
      line, col = Vertical.line_of(state.vertical, record, col_idx), Vertical.value_start(state.vertical, col_idx)
      local record_line = Vertical.line_of(state.vertical, record)
      -- Same height on screen, or coming from the grid the whole record from its first line
      view = { topline = was_vertical and math.max(1, line - (saved.lnum - saved.topline)) or record_line }
    end
  else
    local ranges = cell_byte_ranges()
    if was_vertical then
      line = math.min(state.table_top_line + table_layout().data_offset + (index or 1) - 1, last)
      -- From the top when the row fits there, else centred
      local height = vim.api.nvim_win_get_height(win)
      view = { topline = line < height and 1 or line - math.floor(height / 2) }
      col_idx = col_idx or 1
    end
    col = col_idx and ranges[col_idx] and ranges[col_idx].start or 0
  end

  vim.api.nvim_win_call(win, function()
    vim.fn.winrestview(view)
  end)
  vim.api.nvim_win_set_cursor(win, { line, col })
end

--- Re-render the displayed result after its view (sort/filter, or grid/vertical) changed, keeping
--- the cursor in place (see restore_cursor)
function UI.refresh_view()
  local buf = state.results_buf
  if not state.current_results or not state.current_view or not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  local win = state.results_win
  local has_win = win ~= nil and vim.api.nvim_win_is_valid(win)
  local was_vertical = state.vertical ~= nil
  local saved, index, col_idx
  if has_win then
    saved = vim.api.nvim_win_call(win, vim.fn.winsaveview)
    index, col_idx = cell_at(saved.lnum, saved.col) -- before re-rendering: uses the old geometry
  end

  render(buf, state.current_results, state.display_opts or {}, true)

  if has_win then
    restore_cursor(win, saved, was_vertical, index, col_idx)
    -- The scroll position may be the same number of lines as before, which fires no WinScrolled
    update_sticky_header()
  end
end

--- The cell the export scopes are taken from: the column under the cursor (any table line) and,
--- on a data row (any line of a vertical record), that row's values. Empty unless the results window
--- is current.
--- @return ExportTarget
function UI.get_cursor_target()
  if not (state.results_win and vim.api.nvim_get_current_win() == state.results_win) then
    return {}
  end
  local cursor = vim.api.nvim_win_get_cursor(0)
  local index, col_idx = cell_at(cursor[1], cursor[2])
  -- A record line has a row but no column
  local has_row = index and (col_idx or state.vertical)
  return {
    col = column_at_cursor(),
    row = has_row and state.current_results and state.current_results.rows[state.visible_rows[index]] or nil,
  }
end

--- The query and datasource behind the displayed result (for export context)
--- @return abcql.UI.DisplayOpts
function UI.get_display_opts()
  return state.display_opts or {}
end

--- Get the current query results (for export functionality)
--- @return QueryResult|nil The current results, or nil if none available
function UI.get_current_results()
  return state.current_results
end

--- Get the displayed result as the user sees it: the current results with only the rows left
--- visible by the sort/filter view, in display order
--- @return QueryResult|nil results
--- @return boolean filtered True when the view hides some of the loaded rows
function UI.get_visible_results()
  local results = state.current_results
  if not results or not state.visible_rows then
    return results, false
  end
  local visible = vim.tbl_extend("force", {}, results)
  visible.rows = require("abcql.ui.view").rows(results, state.visible_rows)
  return visible, #visible.rows < #(results.rows or {})
end

--- Whether the results panel is currently visible
--- @return boolean
function UI.results_visible()
  return state.results_win ~= nil and vim.api.nvim_win_is_valid(state.results_win)
end

--- Whether the tree panel is currently visible
--- @return boolean
function UI.tree_visible()
  return state.datasource_tree_win ~= nil and vim.api.nvim_win_is_valid(state.datasource_tree_win)
end

--- Editor buffer currently anchoring the layout (nil when closed)
--- @return number|nil
function UI.get_editor_buf()
  return state.editor_buf
end

--- Editor window anchoring the layout (nil when closed)
--- @return number|nil
function UI.get_editor_win()
  return UI.is_valid() and state.editor_win or nil
end

return UI
