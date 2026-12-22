local M = {}

local Nulls = require("abcql.db.nulls")

-- Box-drawing characters for table borders
-- Using Unicode box-drawing block (U+2500-U+257F)
M.border = {
  -- Horizontal and vertical lines
  horizontal = "─",
  vertical = "│",
  -- Corners
  top_left = "┌",
  top_right = "┐",
  bottom_left = "└",
  bottom_right = "┘",
  -- T-junctions
  top_tee = "┬",
  bottom_tee = "┴",
  left_tee = "├",
  right_tee = "┤",
  -- Cross
  cross = "┼",
}

--- Truncate a string to a maximum length with ellipsis
--- @param str string The string to truncate
--- @param max_len number Maximum length including ellipsis
--- @return string The truncated string
function M.truncate(str, max_len)
  local display_width = vim.fn.strdisplaywidth(str)
  if display_width <= max_len then
    return str
  end
  if max_len <= 3 then
    return string.rep(".", max_len)
  end

  -- Binary search for the right byte position to truncate at
  local low, high = 1, #str
  local best_pos = 1

  while low <= high do
    local mid = math.floor((low + high) / 2)
    local substr = str:sub(1, mid)
    local width = vim.fn.strdisplaywidth(substr)

    if width <= max_len - 3 then
      best_pos = mid
      low = mid + 1
    else
      high = mid - 1
    end
  end

  return str:sub(1, best_pos) .. "..."
end

--- Pad a string to the right with spaces
--- @param str string The string to pad
--- @param len number Target length after padding
--- @return string The padded string
function M.pad_right(str, len)
  local display_width = vim.fn.strdisplaywidth(str)
  if display_width > len then
    return M.truncate(str, len)
  end
  return str .. string.rep(" ", len - display_width)
end

--- Format a duration in milliseconds for display
--- @param ms number Duration in milliseconds
--- @return string Formatted duration string (e.g., "500ms", "2.50s", "2m 5s")
function M.format_duration(ms)
  if ms < 1000 then
    return string.format("%dms", ms)
  elseif ms < 60000 then
    return string.format("%.2fs", ms / 1000)
  else
    local minutes = math.floor(ms / 60000)
    local seconds = math.floor((ms % 60000) / 1000)
    return string.format("%dm %ds", minutes, seconds)
  end
end

--- Format a time in the local zone with its UTC offset (RFC 3339, with a space instead of the "T")
--- @param time number Seconds since the epoch, as os.time() returns
--- @return string Formatted time (e.g., "2026-12-22 14:29:31+02:00")
function M.format_timestamp(time)
  local offset = os.date("%z", time):gsub("^([+-]%d%d)(%d%d)$", "%1:%2")
  return os.date("%Y-%m-%d %H:%M:%S", time) .. offset
end

--- Format a count with thousands separators
--- @param count number
--- @return string Formatted number (e.g., "1,234,567")
function M.format_number(count)
  local formatted = tostring(count):reverse():gsub("(%d%d%d)", "%1,"):reverse()
  return (formatted:gsub("^,", ""))
end

--- Format a row count for display
--- @param count number Number of rows
--- @return string Formatted row count (e.g., "1 row" or "1,234,567 rows")
function M.format_row_count(count)
  if count == 1 then
    return "1 row"
  end
  return M.format_number(count) .. " rows"
end

--- Calculate column widths based on headers and data
--- @param columns table Array of column names
--- @param rows table Array of row arrays
--- @param max_width number Maximum width for any column (default 50)
--- @return table Array of column widths
function M.calculate_column_widths(columns, rows, max_width)
  max_width = max_width or 50
  local widths = {}

  for i, col in ipairs(columns) do
    widths[i] = vim.fn.strdisplaywidth(col)
  end

  for _, row in ipairs(rows) do
    for i = 1, #widths do
      local cell = row[i]
      local cell_str = Nulls.text(cell)
      -- Sanitize for consistent width calculation
      cell_str = M.sanitize_for_display(cell_str)
      local cell_len = vim.fn.strdisplaywidth(cell_str)
      if cell_len > widths[i] then
        widths[i] = math.min(cell_len, max_width)
      end
    end
  end

  return widths
end

--- Sanitize a string for single-line display by replacing control characters
--- @param str string The string to sanitize
--- @return string The sanitized string
function M.sanitize_for_display(str)
  -- Replace newlines, carriage returns, and tabs with visible placeholders
  return str:gsub("\r\n", " "):gsub("\n", " "):gsub("\r", " "):gsub("\t", " ")
end

--- Table layouts. A table line is `prefix .. cell .. sep .. cell .. suffix`, each cell padded to its
--- column width. `header_offset`/`data_offset` count lines from the table's first line to the
--- header row and to the first data row.
---@class abcql.ui.TableLayout
---@field name "boxed"|"minimal"
---@field prefix string
---@field sep string
---@field suffix string
---@field boxed boolean Top/bottom borders and a box-drawn header separator
---@field header_offset number
---@field data_offset number
---@field gutter_width number|nil Digits of the row-number gutter at the start of each line (see with_gutter)

---@type table<string, abcql.ui.TableLayout>
M.layouts = {
  boxed = {
    name = "boxed",
    prefix = M.border.vertical .. " ",
    sep = " " .. M.border.vertical .. " ",
    suffix = " " .. M.border.vertical,
    boxed = true,
    header_offset = 1,
    data_offset = 3,
  },
  minimal = {
    name = "minimal",
    prefix = " ",
    sep = "  ",
    suffix = " ",
    boxed = false,
    header_offset = 0,
    data_offset = 2,
  },
}

--- Layout for a `ui.table_style` value (unknown values fall back to "minimal")
--- @param style string|nil
--- @return abcql.ui.TableLayout
function M.layout(style)
  return M.layouts[style] or M.layouts.minimal
end

--- A layout with a row-number gutter in front of the table: `" " .. number .. " "`, right-aligned
--- to `digits`. The gutter becomes part of `prefix` (blank on the header and rule lines), so
--- every line keeps the same byte/display offsets; format_row fills in the number.
--- @param layout abcql.ui.TableLayout
--- @param digits number Width of the largest row number
--- @return abcql.ui.TableLayout
function M.with_gutter(layout, digits)
  return vim.tbl_extend("force", layout, {
    prefix = string.rep(" ", digits + 2) .. layout.prefix,
    gutter_width = digits,
  })
end

--- Blank space covering a layout's row-number gutter ("" without one), for lines drawn outside
--- format_row (box borders, the "no rows" message)
--- @param layout abcql.ui.TableLayout
--- @return string
function M.gutter_blank(layout)
  return layout.gutter_width and string.rep(" ", layout.gutter_width + 2) or ""
end

--- Pad a string to the left with spaces (right-aligns it)
--- @param str string
--- @param len number
--- @return string
function M.pad_left(str, len)
  local display_width = vim.fn.strdisplaywidth(str)
  if display_width > len then
    return M.truncate(str, len)
  end
  return string.rep(" ", len - display_width) .. str
end

--- Format a row with proper column widths and padding
--- @param row table Array of cell values
--- @param widths table Array of column widths
--- @param layout abcql.ui.TableLayout|nil Defaults to the boxed layout
--- @param aligns ("left"|"right")[]|nil Per-column alignment (default left)
--- @param row_number number|nil Number shown in the layout's gutter (data rows only)
--- @return string Formatted row string
function M.format_row(row, widths, layout, aligns, row_number)
  layout = layout or M.layouts.boxed
  local cells = {}
  for i = 1, #widths do
    local cell = row[i]
    local cell_str = Nulls.text(cell)
    -- Sanitize for single-line display
    cell_str = M.sanitize_for_display(cell_str)
    local width = widths[i]
    local cell_width = vim.fn.strdisplaywidth(cell_str)
    if cell_width > width then
      cell_str = M.truncate(cell_str, width)
    end
    local pad = (aligns and aligns[i] == "right") and M.pad_left or M.pad_right
    table.insert(cells, pad(cell_str, width))
  end
  local prefix = layout.prefix
  if layout.gutter_width and row_number then
    prefix = " " .. M.pad_left(tostring(row_number), layout.gutter_width) .. prefix:sub(layout.gutter_width + 2)
  end
  return prefix .. table.concat(cells, layout.sep) .. layout.suffix
end

--- Display width of a table line in a layout
--- @param widths number[]
--- @param layout abcql.ui.TableLayout
--- @return number
function M.table_width(widths, layout)
  local total = vim.fn.strdisplaywidth(layout.prefix) + vim.fn.strdisplaywidth(layout.suffix)
  for i, width in ipairs(widths) do
    total = total + width + (i > 1 and vim.fn.strdisplaywidth(layout.sep) or 0)
  end
  return total
end

--- The line under the header row: a box-drawn separator, or one rule across the minimal table
--- @param widths number[]
--- @param layout abcql.ui.TableLayout|nil Defaults to the boxed layout
--- @return string
function M.create_header_rule(widths, layout)
  layout = layout or M.layouts.boxed
  if layout.boxed then
    return M.gutter_blank(layout) .. M.create_separator(widths)
  end
  local inner = M.table_width(widths, layout) - vim.fn.strdisplaywidth(layout.prefix .. layout.suffix)
  return layout.prefix .. string.rep(M.border.horizontal, inner) .. layout.suffix
end

--- Create the top border line
--- @param widths table Array of column widths
--- @return string Top border line string
function M.create_top_border(widths)
  local parts = {}
  for _, width in ipairs(widths) do
    table.insert(parts, string.rep(M.border.horizontal, width + 2))
  end
  return M.border.top_left .. table.concat(parts, M.border.top_tee) .. M.border.top_right
end

--- Create a separator line between header and data rows
--- @param widths table Array of column widths
--- @return string Separator line string
function M.create_separator(widths)
  local parts = {}
  for _, width in ipairs(widths) do
    table.insert(parts, string.rep(M.border.horizontal, width + 2))
  end
  return M.border.left_tee .. table.concat(parts, M.border.cross) .. M.border.right_tee
end

--- Create the bottom border line
--- @param widths table Array of column widths
--- @return string Bottom border line string
function M.create_bottom_border(widths)
  local parts = {}
  for _, width in ipairs(widths) do
    table.insert(parts, string.rep(M.border.horizontal, width + 2))
  end
  return M.border.bottom_left .. table.concat(parts, M.border.bottom_tee) .. M.border.bottom_right
end

return M
