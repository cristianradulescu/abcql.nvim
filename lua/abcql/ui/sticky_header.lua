--- Sticky column header for the results window.
---
--- A one-line, non-focusable float over the top of the results window that shows the header row
--- of the table once it has scrolled out of view. The float displays the *same buffer* as the
--- results window, scrolled to the header line with the same `leftcol`, so highlights and
--- horizontal scrolling come for free and the buffer itself is untouched.
---
--- It is the header line itself, not a popup about it: no border, the pane's background, and the
--- header's groups swapped for underlined copies (`AbcqlStickyHeader`/`AbcqlStickyBorder`) so the
--- rule that sits under the in-buffer header comes along on the same line.
---
--- A vertical result has no header row: there the float pins the record line of the record being
--- scrolled through (`update_record`), drawn in a buffer of its own because it also says which
--- record of how many it is.
local M = {}

M.WINHIGHLIGHT = table.concat({
  "NormalFloat:AbcqlResultsNormal",
  "AbcqlHeader:AbcqlStickyHeader",
  "AbcqlBorder:AbcqlStickyBorder",
  "AbcqlHeaderSorted:AbcqlStickyHeaderSorted",
  "AbcqlFilterMark:AbcqlStickyFilterMark",
}, ",")

--- For a record line, which brings its own rule
local RECORD_WINHIGHLIGHT = "NormalFloat:AbcqlResultsNormal"

local float_win = nil
local float_parent = nil

local function valid(win)
  return win ~= nil and vim.api.nvim_win_is_valid(win)
end

--- Close the float (no-op when it isn't open)
function M.hide()
  if valid(float_win) then
    pcall(vim.api.nvim_win_close, float_win, true)
  end
  float_win, float_parent = nil, nil
end

--- Open the float over the first line of a window, or resize the one already there
--- @param win number Results window
--- @param buf number Buffer to show
--- @param winhighlight string
local function open(win, buf, winhighlight)
  local config = {
    relative = "win",
    win = win,
    row = 0,
    col = 0,
    width = vim.api.nvim_win_get_width(win),
    height = 1,
    focusable = false,
    -- Explicit: a float without one gets the global 'winborder'
    border = "none",
    style = "minimal",
    zindex = 40,
  }
  if valid(float_win) and float_parent == win and vim.api.nvim_win_get_buf(float_win) == buf then
    vim.api.nvim_win_set_config(float_win, config)
    return
  end
  M.hide()
  float_win = vim.api.nvim_open_win(buf, false, vim.tbl_extend("force", config, { noautocmd = true }))
  float_parent = win
  vim.wo[float_win].wrap = false
  vim.wo[float_win].sidescrolloff = 0
  vim.wo[float_win].winhighlight = winhighlight
  vim.wo[float_win].winfixbuf = true
end

--- Show, move or hide the float to match the results window's scroll position
--- @param win number|nil Results window
--- @param header_lnum number|nil 1-based buffer line of the header row (nil when there is no table)
function M.update(win, header_lnum)
  if not (valid(win) and header_lnum) then
    return M.hide()
  end
  local buf = vim.api.nvim_win_get_buf(win)
  local view = vim.api.nvim_win_call(win, vim.fn.winsaveview)
  if view.topline <= header_lnum then
    return M.hide()
  end

  open(win, buf, M.WINHIGHLIGHT)

  -- The cursor has to sit inside the visible columns or Neovim scrolls horizontally to reach it
  local col = math.max(vim.fn.virtcol2col(float_win, header_lnum, view.leftcol + 1) - 1, 0)
  vim.api.nvim_win_call(float_win, function()
    vim.fn.winrestview({ topline = header_lnum, lnum = header_lnum, col = col, leftcol = view.leftcol })
  end)
end

--- The same for a vertical result: pin the record line of the record at the top of the window, once
--- that line itself has scrolled out of view
--- @param win number|nil Results window
--- @param layout abcql.ui.VerticalLayout|nil
function M.update_record(win, layout)
  if not (valid(win) and layout) then
    return M.hide()
  end
  local Vertical = require("abcql.ui.vertical")
  local record, field = Vertical.locate(layout, vim.api.nvim_win_call(win, vim.fn.winsaveview).topline)
  if not (record and field) then
    return M.hide()
  end

  local buf = valid(float_win) and vim.api.nvim_win_get_buf(float_win) or nil
  if not buf or buf == vim.api.nvim_win_get_buf(win) then
    buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = "wipe"
  end
  local text, marks = "", {}
  for _, part in ipairs(Vertical.sticky_line(layout, record, vim.api.nvim_win_get_width(win))) do
    table.insert(marks, { part[2], #text, #text + #part[1] })
    text = text .. part[1]
  end
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { text })
  local highlights = require("abcql.ui.highlights")
  highlights.clear(buf)
  for _, mark in ipairs(marks) do
    highlights.add(buf, mark[1], 0, mark[2], mark[3])
  end
  open(win, buf, RECORD_WINHIGHLIGHT)
end

return M
