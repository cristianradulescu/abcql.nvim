--- Highlight groups for abcql results pane
local M = {}

local Nulls = require("abcql.db.nulls")

local chip_groups

--- Namespace for abcql extmarks
M.ns = vim.api.nvim_create_namespace("abcql_results")

--- Clear all highlights from a buffer
--- @param buf number Buffer ID
function M.clear(buf)
  vim.api.nvim_buf_clear_namespace(buf, M.ns, 0, -1)
end

--- Highlight a byte range on a line via an extmark (nvim_buf_add_highlight is deprecated)
--- @param buf number Buffer ID
--- @param group string Highlight group
--- @param line number 0-indexed line
--- @param col_start number 0-indexed start byte
--- @param col_end number End byte (exclusive), or -1 for end of line
function M.add(buf, group, line, col_start, col_end)
  if line < 0 or line >= vim.api.nvim_buf_line_count(buf) then
    return
  end
  local opts = { hl_group = group, priority = 100 }
  if col_end == -1 then
    opts.end_row = line + 1
    opts.end_col = 0
    opts.hl_eol = true
  else
    opts.end_col = col_end
  end
  pcall(vim.api.nvim_buf_set_extmark, buf, M.ns, line, col_start, opts)
end

--- Foreground colour of a highlight group (links followed), nil when it has none
--- @param group string
--- @return number|nil
local function fg_of(group)
  return vim.api.nvim_get_hl(0, { name = group, link = false }).fg
end

--- Define highlight groups with sensible defaults
--- These link to existing highlight groups so they adapt to the user's colorscheme
function M.setup()
  -- A colorscheme switch runs `:highlight clear`, which drops these groups: define them again
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = vim.api.nvim_create_augroup("abcql_highlights", { clear = true }),
    callback = function()
      M.setup()
    end,
  })

  -- Table structure
  vim.api.nvim_set_hl(0, "AbcqlBorder", { link = "Comment", default = true })
  vim.api.nvim_set_hl(0, "AbcqlHeader", { bold = true, default = true })
  vim.api.nvim_set_hl(0, "AbcqlHeaderSeparator", { link = "Comment", default = true })
  -- The sorted column's header (name and ▲/▼), and the ≈ in front of a filtered column's name
  vim.api.nvim_set_hl(0, "AbcqlHeaderSorted", { link = "Function", default = true })
  vim.api.nvim_set_hl(0, "AbcqlFilterMark", { link = "DiagnosticWarn", default = true })
  -- "N rows hidden by the filter" under the table
  vim.api.nvim_set_hl(0, "AbcqlHint", { link = "Comment", default = true })
  vim.api.nvim_set_hl(0, "AbcqlHintKey", { link = "Special", default = true })

  -- Cell values
  vim.api.nvim_set_hl(0, "AbcqlNull", { link = "Comment", default = true })
  vim.api.nvim_set_hl(0, "AbcqlNumber", { link = "Number", default = true })
  vim.api.nvim_set_hl(0, "AbcqlString", { link = "String", default = true })
  vim.api.nvim_set_hl(0, "AbcqlBoolean", { link = "Boolean", default = true })
  vim.api.nvim_set_hl(0, "AbcqlBinary", { link = "Special", default = true })
  vim.api.nvim_set_hl(0, "AbcqlDate", { link = "Type", default = true })

  -- Alternating rows: no stripes by default. A background set here hides 'cursorline' on those
  -- rows (extmark highlights win over CursorLine), so stripes are opt-in.
  vim.api.nvim_set_hl(0, "AbcqlRowEven", { default = true })
  vim.api.nvim_set_hl(0, "AbcqlRowOdd", { default = true })
  vim.api.nvim_set_hl(0, "AbcqlRowNumber", { link = "LineNr", default = true })

  -- Footer/metadata
  vim.api.nvim_set_hl(0, "AbcqlFooter", { link = "Comment", default = true })
  vim.api.nvim_set_hl(0, "AbcqlRowCount", { link = "Number", default = true })
  vim.api.nvim_set_hl(0, "AbcqlDuration", { link = "String", default = true })

  -- Status indicators
  vim.api.nvim_set_hl(0, "AbcqlSuccess", { link = "DiagnosticOk", default = true })
  vim.api.nvim_set_hl(0, "AbcqlError", { link = "DiagnosticError", default = true })
  -- The first line of an error, and the "N rows affected" line of a write
  vim.api.nvim_set_hl(0, "AbcqlErrorTitle", { fg = fg_of("DiagnosticError"), bold = true, default = true })
  vim.api.nvim_set_hl(0, "AbcqlSuccessTitle", { fg = fg_of("DiagnosticOk"), bold = true, default = true })
  -- The previous result, dimmed while a query runs
  vim.api.nvim_set_hl(0, "AbcqlStale", { link = "Comment", default = true })
  -- The ↶ of the history chip
  vim.api.nvim_set_hl(0, "AbcqlHistory", { link = "Special", default = true })

  -- Background of the last executed statement in the editor
  vim.api.nvim_set_hl(0, "AbcqlRunOk", { link = "DiffAdd", default = true })
  vim.api.nvim_set_hl(0, "AbcqlRunError", { link = "DiffDelete", default = true })
  -- Sign-column bar and line number of the last executed statement (ui.run_marker = "sign")
  vim.api.nvim_set_hl(0, "AbcqlRunOkSign", { link = "DiagnosticOk", default = true })
  vim.api.nvim_set_hl(0, "AbcqlRunErrorSign", { link = "DiagnosticError", default = true })
  -- The statement that is running (blue bar, or with ui.run_marker = "line" a background)
  vim.api.nvim_set_hl(0, "AbcqlRunRunning", { link = "DiffChange", default = true })
  vim.api.nvim_set_hl(0, "AbcqlRunRunningSign", { link = "DiagnosticInfo", default = true })
  vim.api.nvim_set_hl(0, "AbcqlWarning", { link = "DiagnosticWarn", default = true })

  -- History query display
  vim.api.nvim_set_hl(0, "AbcqlQueryLabel", { link = "Title", default = true })

  -- Winbar (editor datasource label + results context)
  vim.api.nvim_set_hl(0, "AbcqlWinbarLabel", { link = "Title", default = true })
  vim.api.nvim_set_hl(0, "AbcqlTabInactive", { link = "Comment", default = true })
  vim.api.nvim_set_hl(0, "AbcqlDatasource", { link = "Function", default = true })
  vim.api.nvim_set_hl(0, "AbcqlReadonly", { link = "DiagnosticWarn", default = true })
  vim.api.nvim_set_hl(0, "AbcqlTransaction", { link = "ErrorMsg", default = true })
  vim.api.nvim_set_hl(0, "AbcqlRunning", { link = "DiagnosticInfo", default = true })
  vim.api.nvim_set_hl(0, "AbcqlTruncated", { link = "DiagnosticWarn", default = true })
  -- Background of the winbar chips (status, filters, sort); the text inside keeps its own
  -- group's colour on this background (see chip_group)
  vim.api.nvim_set_hl(0, "AbcqlChip", { link = "CursorLine", default = true })

  -- The results pane's own background, so it doesn't read as more of the editor above it
  vim.api.nvim_set_hl(0, "AbcqlResultsNormal", { link = "NormalFloat", default = true })

  -- Datasource tree
  vim.api.nvim_set_hl(0, "AbcqlTreeTitle", { link = "Title", default = true })
  vim.api.nvim_set_hl(0, "AbcqlTreeIcon", { link = "Special", default = true })
  vim.api.nvim_set_hl(0, "AbcqlTreeType", { link = "Comment", default = true })
  vim.api.nvim_set_hl(0, "AbcqlTreeActive", { link = "Function", default = true })
  -- Right-aligned metadata column (counts, types, engine)
  vim.api.nvim_set_hl(0, "AbcqlTreeMeta", { link = "Comment", default = true })
  -- Readonly badge (RO) in the tree: background from AbcqlReadonly's colour, see setup_badges
  vim.api.nvim_set_hl(0, "AbcqlTreeReadonly", { link = "AbcqlReadonly", default = true })

  -- Chip variants are derived from the groups above: drop them so they are derived again
  chip_groups = {}
  M.setup_tabs()
  M.setup_results_bar()
  M.setup_sticky_header()
  M.setup_badges()
end

--- Derived chip groups already defined ("AbcqlChip" .. suffix → true)
chip_groups = {}

--- The group to draw `group`'s text inside a chip: its foreground (and bold/italic) on
--- AbcqlChip's background. Defined on first use, again after a colorscheme change.
--- @param group string|nil nil for the chip's own text colour
--- @return string
function M.chip_group(group)
  if not group or group == "AbcqlChip" then
    return "AbcqlChip"
  end
  local name = "AbcqlChip" .. group:gsub("^Abcql", "")
  if not chip_groups[name] then
    local chip = vim.api.nvim_get_hl(0, { name = "AbcqlChip", link = false })
    local base = vim.api.nvim_get_hl(0, { name = group, link = false })
    vim.api.nvim_set_hl(0, name, {
      fg = base.fg or chip.fg,
      bg = chip.bg,
      bold = base.bold or chip.bold,
      italic = base.italic,
      ctermfg = base.ctermfg or chip.ctermfg,
      ctermbg = chip.ctermbg,
    })
    chip_groups[name] = true
  end
  return name
end

--- Badges (the tree's RO) read as a coloured block: the group's colour as background, the
--- pane's background as text. Skipped when the user set the badge group themselves.
function M.setup_badges()
  local current = vim.api.nvim_get_hl(0, { name = "AbcqlTreeReadonly" })
  if not (current.link == "AbcqlReadonly" and current.default) then
    return
  end
  local color = vim.api.nvim_get_hl(0, { name = "AbcqlReadonly", link = false })
  local normal = vim.api.nvim_get_hl(0, { name = "Normal", link = false })
  if color.fg then
    vim.api.nvim_set_hl(0, "AbcqlTreeReadonly", {
      fg = normal.bg,
      bg = color.fg,
      bold = true,
      ctermfg = normal.ctermbg,
      ctermbg = color.ctermfg,
    })
  end
end

--- The active Result/Output tab: Title's colour, bold and underlined in that colour, on the
--- winbar's own background (no chip background, so tabs and chips don't look alike).
function M.setup_tabs()
  local title = vim.api.nvim_get_hl(0, { name = "Title", link = false })
  vim.api.nvim_set_hl(0, "AbcqlTabActive", {
    fg = title.fg,
    sp = title.fg,
    ctermfg = title.ctermfg,
    bold = true,
    underline = true,
    default = true,
  })
end

--- 'winhighlight' of the results window: its background, and its winbar as a full-width band
M.RESULTS_WINHIGHLIGHT = table.concat({
  "Normal:AbcqlResultsNormal",
  "NormalNC:AbcqlResultsNormal",
  "WinBar:AbcqlResultsBar",
  "WinBarNC:AbcqlResultsBar",
}, ",")

--- How much of Title's colour goes into the results winbar's band
local BAR_TINT = 0.2

--- The results winbar's band: the editor background tinted with Title's colour, so the top edge of
--- the pane stands out in any colorscheme. StatusLine when there is nothing to mix (a transparent
--- background, no GUI colours).
function M.setup_results_bar()
  local normal = vim.api.nvim_get_hl(0, { name = "Normal", link = false })
  local title = vim.api.nvim_get_hl(0, { name = "Title", link = false })
  if not (normal.bg and title.fg) then
    vim.api.nvim_set_hl(0, "AbcqlResultsBar", { link = "StatusLine", default = true })
    return
  end
  local bg = 0
  for _, unit in ipairs({ 0x10000, 0x100, 1 }) do
    local from = math.floor(normal.bg / unit) % 256
    local to = math.floor(title.fg / unit) % 256
    bg = bg + math.floor(from + (to - from) * BAR_TINT + 0.5) * unit
  end
  local status = vim.api.nvim_get_hl(0, { name = "StatusLine", link = false })
  vim.api.nvim_set_hl(0, "AbcqlResultsBar", {
    fg = normal.fg,
    bg = bg,
    ctermfg = status.ctermfg,
    ctermbg = status.ctermbg,
    cterm = status.cterm,
    default = true,
  })
end

--- The sticky header float shows the header line alone, without the rule line under it, so it
--- remaps the header line's groups (see `sticky_header`) to copies underlined in the rule's colour:
--- the float reads as the in-buffer header and its rule, in one line.
function M.setup_sticky_header()
  local rule = vim.api.nvim_get_hl(0, { name = "AbcqlHeaderSeparator", link = false })
  for _, pair in ipairs({
    { "AbcqlStickyHeader", "AbcqlHeader" },
    { "AbcqlStickyBorder", "AbcqlBorder" },
    { "AbcqlStickyHeaderSorted", "AbcqlHeaderSorted" },
    { "AbcqlStickyFilterMark", "AbcqlFilterMark" },
  }) do
    local base = vim.api.nvim_get_hl(0, { name = pair[2], link = false })
    local spec = vim.tbl_extend("force", base, { underline = true, sp = rule.fg, default = true })
    vim.api.nvim_set_hl(0, pair[1], spec)
  end
end

--- Check if a string looks like a number
--- @param str string
--- @return boolean
function M.is_number(str)
  if str == nil or str == "" or str == "NULL" then
    return false
  end
  -- Match integers, decimals, negative numbers, scientific notation
  return str:match("^%-?%d+%.?%d*$") ~= nil or str:match("^%-?%d+%.%d+[eE][+-]?%d+$") ~= nil
end

--- Check if a string is a hex literal, which is how abcql-backend renders binary values
--- @param str string
--- @return boolean
--- Check if a string is a date or datetime (YYYY-MM-DD, optionally followed by a time)
--- @param str string
--- @return boolean
local function is_date(str)
  return str:match("^%d%d%d%d%-%d%d%-%d%d$") ~= nil or str:match("^%d%d%d%d%-%d%d%-%d%d[ T]%d%d:%d%d") ~= nil
end

local function is_binary(str)
  return str:match("^0x%x+$") ~= nil
end

--- Check if a string looks like a boolean
--- @param str string
--- @return boolean
local function is_boolean(str)
  if str == nil then
    return false
  end
  local lower = str:lower()
  return lower == "true" or lower == "false" or lower == "1" or lower == "0"
end

--- Find where each column's cell starts and ends in a rendered table line
--- Walks the line by display width (prefix, then width + separator per column), so multibyte text
--- in earlier cells doesn't skew the offsets.
--- @param line string
--- @param widths number[] Column widths
--- @param layout abcql.ui.TableLayout|nil Defaults to the boxed layout
--- @return { start: number, stop: number, width: number }[] 1-based byte index of the cell's first byte, and of the byte after it
function M.column_starts(line, widths, layout)
  layout = layout or require("abcql.ui.format").layouts.boxed
  local sep_width = vim.fn.strdisplaywidth(layout.sep)
  local bounds = {}
  local target = vim.fn.strdisplaywidth(layout.prefix)
  for i, width in ipairs(widths) do
    bounds[i] = { start_disp = target, stop_disp = target + width }
    target = target + width + sep_width
  end
  local starts = {}
  local col_idx = 1
  local byte_pos, disp = 1, 0
  local chars = vim.fn.split(line, "\\zs")
  table.insert(chars, "") -- sentinel: the end of the line closes the last cell
  for _, ch in ipairs(chars) do
    local b = bounds[col_idx]
    if not b then
      break
    end
    if disp >= b.start_disp and not starts[col_idx] then
      starts[col_idx] = { start = byte_pos, width = widths[col_idx] }
    end
    if disp >= b.stop_disp and starts[col_idx] then
      starts[col_idx].stop = byte_pos
      col_idx = col_idx + 1
      b = bounds[col_idx]
      if b and disp >= b.start_disp then
        starts[col_idx] = { start = byte_pos, width = widths[col_idx] }
      end
    end
    byte_pos = byte_pos + #ch
    disp = disp + vim.fn.strdisplaywidth(ch)
  end
  for i, info in pairs(starts) do
    info.stop = info.stop or (#line + 1)
    starts[i] = info
  end
  return starts
end

--- 0-indexed byte range of the text inside a cell, padding excluded (nil for an empty cell)
--- @param line string
--- @param info { start: number, stop: number }
--- @return number|nil, number|nil
local function content_range(line, info)
  local cell = line:sub(info.start, info.stop - 1)
  local first = cell:find("%S")
  if not first then
    return nil, nil
  end
  local last = #cell - (cell:reverse():find("%S") - 1)
  return info.start - 1 + first - 1, info.start - 1 + last
end

--- Apply highlights to the results buffer
--- @param buf number Buffer ID
--- @param results table Query results with headers and rows
--- @param line_offset number Line of the table's first line (0-indexed)
--- @param widths table Column widths array
--- @param layout abcql.ui.TableLayout|nil Defaults to the boxed layout
--- @param marks abcql.ui.HeaderMarks|nil The sorted and filtered columns (their header labels carry the marks)
function M.apply_highlights(buf, results, line_offset, widths, layout, marks)
  marks = marks or {}
  layout = layout or require("abcql.ui.format").layouts.boxed
  local headers = results.headers or {}
  local rows = results.rows or {}

  if #headers == 0 then
    return
  end

  local header_line = line_offset + layout.header_offset
  local data_line = line_offset + layout.data_offset
  local last_line = data_line + #rows + (layout.boxed and 1 or 0)
  local lines = vim.api.nvim_buf_get_lines(buf, line_offset, last_line, false)
  local function line_at(lnum)
    return lines[lnum - line_offset + 1] or ""
  end

  if layout.boxed then
    M.add(buf, "AbcqlBorder", line_offset, 0, -1)
  end

  -- Header row: the header text, and the gaps between (separators, padding, gutter) as border.
  -- The two never overlap: overlapping extmark highlights combine, so a header over the border
  -- would inherit its colour and italic.
  local header_text = line_at(header_line)
  local gap_start = 0
  for i, info in ipairs(M.column_starts(header_text, widths, layout)) do
    local s, e = content_range(header_text, info)
    if headers[i] and s then
      M.add(buf, "AbcqlBorder", header_line, gap_start, s)
      local group = marks.sorted == i and "AbcqlHeaderSorted" or "AbcqlHeader"
      local mark = M.FILTER_MARK
      if marks.filtered and marks.filtered[i] and header_text:sub(s + 1, s + #mark) == mark then
        M.add(buf, "AbcqlFilterMark", header_line, s, s + #mark)
        s = s + #mark
      end
      M.add(buf, group, header_line, s, e)
      gap_start = e --[[@as number]]
    end
  end
  M.add(buf, "AbcqlBorder", header_line, gap_start, #header_text)

  M.add(buf, "AbcqlHeaderSeparator", header_line + 1, 0, #line_at(header_line + 1))

  -- Data rows
  for row_idx, row in ipairs(rows) do
    local line_num = data_line + row_idx - 1
    local text = line_at(line_num)
    local row_hl = (row_idx % 2 == 0) and "AbcqlRowEven" or "AbcqlRowOdd"

    -- Alternating row background, as wide as the table (not to the window edge)
    M.add(buf, row_hl, line_num, 0, #text)
    if layout.gutter_width then
      M.add(buf, "AbcqlRowNumber", line_num, 0, layout.gutter_width + 1)
    end
    if layout.boxed then
      M.add(buf, "AbcqlBorder", line_num, 0, #text)
    end

    -- Byte offsets are per line: a cell can hold multibyte text that shifts the columns after it
    for i, info in ipairs(M.column_starts(text, widths, layout)) do
      local cell = row[i]
      local cell_str = Nulls.text(cell)
      local s, e = content_range(text, info)
      if s then
        local cell_hl
        -- only SQL NULL: a text value 'NULL' is highlighted as the string it is
        if Nulls.is_null(cell) then
          cell_hl = "AbcqlNull"
        elseif is_boolean(cell_str) then
          cell_hl = "AbcqlBoolean"
        elseif M.is_number(cell_str) then
          cell_hl = "AbcqlNumber"
        elseif is_date(cell_str) then
          cell_hl = "AbcqlDate"
        elseif is_binary(cell_str) then
          cell_hl = "AbcqlBinary"
        else
          cell_hl = "AbcqlString"
        end
        M.add(buf, cell_hl, line_num, s, e)
      end
    end
  end

  if layout.boxed then
    M.add(buf, "AbcqlBorder", data_line + #rows, 0, -1)
  end
end

--- Glyph in front of a filtered column's header name (followed by a space)
M.FILTER_MARK = "≈"

---@class abcql.ui.HeaderMarks
---@field sorted number|nil Index of the sorted column
---@field filtered table<number, boolean>|nil Columns a filter applies to

--- Show virtual lines under a buffer line (they take no buffer line, so table geometry is
--- unchanged); they scroll horizontally with the text.
--- @param buf number
--- @param line number 0-indexed line the virtual lines go under
--- @param virt_lines { [1]: string, [2]: string }[][] Per line: text and highlight group pairs
function M.add_virtual_lines(buf, line, virt_lines)
  if line < 0 or line >= vim.api.nvim_buf_line_count(buf) then
    return
  end
  pcall(vim.api.nvim_buf_set_extmark, buf, M.ns, line, 0, {
    virt_lines = virt_lines,
    virt_lines_overflow = "scroll",
  })
end

--- Apply highlights for footer (row count, duration)
--- @param buf number Buffer ID
--- @param line_num number Line number (0-indexed)
function M.apply_footer_highlight(buf, line_num)
  M.add(buf, "AbcqlFooter", line_num, 0, -1)
end

return M
