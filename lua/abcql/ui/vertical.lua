--- Vertical results: one block of lines per record, one line per field (like mysql's `\G` or psql's
--- `\x`).
---
---    7 ──────────────────────
---        emp_no  10007
---     last_name  Zielinski
---
--- A block is the record line (its number; the rule after it is virtual text, so it reaches the
--- window's edge whatever its width) and one line per field, so a buffer line maps to a record and a
--- field by arithmetic (`locate`/`line_of`). Values are never split over several buffer lines: long
--- ones wrap under the value column through 'breakindentopt' (see `win_options`).
local M = {}

local Format = require("abcql.ui.format")
local Nulls = require("abcql.db.nulls")

--- Longest field name shown (display columns): one long name would push every value to the right
M.MAX_NAME_WIDTH = 30

--- Longest value shown (characters); the K popup shows all of it
M.MAX_VALUE_CHARS = 1000

--- Between a field's name and its value
local GAP = "  "

---@class abcql.ui.VerticalLayout
---@field records number Records on screen
---@field fields number Fields per record
---@field digits number Width of the record numbers
---@field gutter number Display columns before the field names
---@field value_col number Display columns before the values
---@field rule_width number Length of the rule after the record number
---@field names { text: string, start: number, stop: number, value: number }[] Per field: its line up to the value, the 0-based byte range of the name in it, and the byte its value starts at

--- Cut the field names to MAX_NAME_WIDTH (before the sort and filter marks are added, so those are
--- never cut off)
--- @param headers string[]
--- @return string[]
function M.short_names(headers)
  return vim.tbl_map(function(header)
    return Format.truncate((Format.sanitize_for_display(tostring(header))), M.MAX_NAME_WIDTH)
  end, headers)
end

--- Lay out `records` records with these field names
--- @param labels string[] Field names as shown (short_names, with their sort and filter marks)
--- @param records number
--- @param max_number number Largest record number to leave room for (the loaded row count)
--- @return abcql.ui.VerticalLayout
function M.layout(labels, records, max_number)
  local digits = #tostring(math.max(max_number, 1))
  local gutter = digits + 2
  local name_width = 0
  for _, label in ipairs(labels) do
    name_width = math.max(name_width, vim.fn.strdisplaywidth(label))
  end
  local names = {}
  for i, label in ipairs(labels) do
    local text = string.rep(" ", gutter) .. Format.pad_left(label, name_width)
    names[i] = { text = text .. GAP, start = #text - #label, stop = #text, value = #text + #GAP }
  end
  return {
    records = records,
    fields = #labels,
    digits = digits,
    gutter = gutter,
    value_col = gutter + name_width + #GAP,
    -- Not the window's width: the rule is cut at the window's edge, so it survives a resize
    rule_width = vim.o.columns,
    names = names,
  }
end

--- A value on one line, cut to MAX_VALUE_CHARS
--- @param cell any
--- @return string
local function value_text(cell)
  local text = Nulls.text(cell)
  if #text > M.MAX_VALUE_CHARS then
    -- A character is at most 4 bytes: don't scan the whole of a huge value
    local head = text:sub(1, M.MAX_VALUE_CHARS * 4)
    local cut = vim.str_byteindex(head, "utf-32", M.MAX_VALUE_CHARS, false)
    if cut < #text then
      text = text:sub(1, cut) .. "..."
    end
  end
  return (Format.sanitize_for_display(text))
end

--- The number at the start of a record line
--- @param layout abcql.ui.VerticalLayout
--- @param record number
--- @return string
local function record_label(layout, record)
  return " " .. Format.pad_left(tostring(record), layout.digits) .. " "
end

--- Buffer lines of the records
--- @param layout abcql.ui.VerticalLayout
--- @param rows table[]
--- @return string[]
function M.lines(layout, rows)
  local lines = {}
  for record, row in ipairs(rows) do
    lines[#lines + 1] = record_label(layout, record)
    for field, name in ipairs(layout.names) do
      lines[#lines + 1] = name.text .. value_text(row[field])
    end
  end
  return lines
end

--- Record and field at a buffer line
--- @param layout abcql.ui.VerticalLayout
--- @param line number 1-based
--- @return number|nil record nil outside the records
--- @return number|nil field nil on the record line
function M.locate(layout, line)
  local height = layout.fields + 1
  if line < 1 or line > layout.records * height then
    return nil, nil
  end
  local field = (line - 1) % height
  return math.floor((line - 1) / height) + 1, field > 0 and field or nil
end

--- 1-based buffer line of a record's field, or of its record line without one
--- @param layout abcql.ui.VerticalLayout
--- @param record number
--- @param field number|nil
--- @return number
function M.line_of(layout, record, field)
  return (record - 1) * (layout.fields + 1) + 1 + (field or 0)
end

--- 0-based byte column a field's value starts at (0 for the record line)
--- @param layout abcql.ui.VerticalLayout
--- @param field number|nil
--- @return number
function M.value_start(layout, field)
  return field and layout.names[field].value or 0
end

--- Window options a vertical result needs: long values wrap under the value column
--- @param layout abcql.ui.VerticalLayout
--- @return table<string, any>
function M.win_options(layout)
  return {
    wrap = true,
    linebreak = true,
    breakindent = true,
    breakindentopt = "column:" .. layout.value_col,
    showbreak = "NONE",
  }
end

--- Highlight the records: the header's groups for the numbers, names and rule, and the grid's for
--- the values
--- @param buf number
--- @param layout abcql.ui.VerticalLayout
--- @param lines string[] The records' lines, as `lines` built them
--- @param rows table[]
--- @param marks abcql.ui.HeaderMarks The sorted and filtered columns
function M.highlight(buf, layout, lines, rows, marks)
  local highlights = require("abcql.ui.highlights")
  local rule = { { string.rep(Format.border.horizontal, layout.rule_width), "AbcqlHeaderSeparator" } }
  for record, row in ipairs(rows) do
    local line = M.line_of(layout, record) - 1
    highlights.add(buf, "AbcqlHeader", line, 0, layout.gutter)
    vim.api.nvim_buf_set_extmark(buf, highlights.ns, line, layout.gutter, {
      virt_text = rule,
      virt_text_pos = "overlay",
    })
    for field, name in ipairs(layout.names) do
      line = line + 1
      local start = name.start
      if marks.filtered and marks.filtered[field] then
        local stop = start + #highlights.FILTER_MARK
        highlights.add(buf, "AbcqlFilterMark", line, start, stop)
        start = stop
      end
      highlights.add(buf, marks.sorted == field and "AbcqlHeaderSorted" or "AbcqlHeader", line, start, name.stop)
      highlights.add(buf, highlights.cell_group(row[field]), line, name.value, #lines[line + 1])
    end
  end
end

--- The record line pinned over the window while its fields scroll: " 7 ───── 7 of 1,000 "
--- @param layout abcql.ui.VerticalLayout
--- @param record number
--- @param width number Window width
--- @return abcql.ui.RichLine
function M.sticky_line(layout, record, width)
  local label = record_label(layout, record)
  local count = string.format(" %s of %s ", Format.format_number(record), Format.format_number(layout.records))
  local rule = math.max(width - #label - #count, 0)
  return {
    { label, "AbcqlHeader" },
    { string.rep(Format.border.horizontal, rule), "AbcqlHeaderSeparator" },
    { count, "AbcqlHint" },
  }
end

return M
