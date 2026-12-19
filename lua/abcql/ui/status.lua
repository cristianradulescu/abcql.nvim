--- Run status: the lines of the last run get a blue (running), green (ok) or red (error) marker
--- (ui.run_marker: a sign-column bar, or a line background). Only the last run is marked, across
--- all buffers: one statement, or every statement of a batch that ran. A failed run also puts
--- its error on the editor line it points at, as a diagnostic.
---@class abcql.ui.Status
local M = {}

local NS = vim.api.nvim_create_namespace("abcql_run_status")
--- Diagnostics namespace of the last run's error
M.diagnostic_ns = vim.api.nvim_create_namespace("abcql_run_error")
-- The run marker already takes the sign column; the message shows at the end of the line
vim.diagnostic.config({ virtual_text = { prefix = "■" }, signs = false }, M.diagnostic_ns)

--- Line range of a statement (1-indexed, inclusive).
---@class abcql.ui.StatusMark
---@field bufnr number
---@field start_line number
---@field end_line number

--- Remove the marker and the error diagnostic from every buffer.
function M.clear()
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_clear_namespace(buf, NS, 0, -1)
    end
  end
  vim.diagnostic.reset(M.diagnostic_ns)
end

--- Configured marker style: "sign" (sign-column bar + line number, the default) or "line" (background)
--- @return "sign"|"line"
local function marker_style()
  local ok, config = pcall(require, "abcql.config")
  local style = ok and type(config.ui) == "table" and config.ui.run_marker or nil
  return style == "line" and "line" or "sign"
end

--- Highlight groups of a marker, by state: line background, sign-column bar
local GROUPS = {
  ok = { "AbcqlRunOk", "AbcqlRunOkSign" },
  error = { "AbcqlRunError", "AbcqlRunErrorSign" },
  running = { "AbcqlRunRunning", "AbcqlRunRunningSign" },
}

--- Mark one statement's lines (the buffer is valid).
--- @param mark abcql.ui.StatusMark
--- @param kind "ok"|"error"|"running"
local function mark_lines(mark, kind)
  local opts
  if marker_style() == "line" then
    opts = { line_hl_group = GROUPS[kind][1] }
  else
    local hl = GROUPS[kind][2]
    opts = { sign_text = "▎", sign_hl_group = hl, number_hl_group = hl }
  end
  local last = vim.api.nvim_buf_line_count(mark.bufnr)
  for line = mark.start_line, math.min(mark.end_line, last) do
    vim.api.nvim_buf_set_extmark(mark.bufnr, NS, line - 1, 0, opts)
  end
end

--- A statement started: replace the previous marker with a blue one on the running lines.
--- @param mark abcql.ui.StatusMark|nil
function M.running(mark)
  if not mark then
    return
  end
  M.clear()
  if vim.api.nvim_buf_is_valid(mark.bufnr) then
    mark_lines(mark, "running")
  end
end

--- Put a run's error on the editor line it points at (cleared with the marker).
--- @param bufnr number
--- @param line number 0-based
--- @param col number 0-based byte column
--- @param end_col number 0-based byte column the error ends at
--- @param message string
function M.error_at(bufnr, line, col, end_col, message)
  if not vim.api.nvim_buf_is_valid(bufnr) or line >= vim.api.nvim_buf_line_count(bufnr) then
    return
  end
  vim.diagnostic.set(M.diagnostic_ns, bufnr, {
    {
      lnum = line,
      col = col,
      end_col = end_col,
      severity = vim.diagnostic.severity.ERROR,
      source = "abcql",
      message = message,
    },
  })
end

--- Mark the statements of a run by outcome, replacing the previous marker: a green (ok) or red
--- (error) bar in the sign column with the line numbers in the same colour, or with
--- ui.run_marker = "line" a background on every line.
--- @param entries { mark: abcql.ui.StatusMark|nil, err: string|nil }[]
function M.done_all(entries)
  M.clear()
  for _, entry in ipairs(entries) do
    local mark = entry.mark
    if mark and vim.api.nvim_buf_is_valid(mark.bufnr) then
      mark_lines(mark, entry.err and "error" or "ok")
    end
  end
end

--- Mark one statement by outcome (see done_all).
--- @param mark abcql.ui.StatusMark|nil
--- @param err string|nil
function M.done(mark, err)
  if not mark or not vim.api.nvim_buf_is_valid(mark.bufnr) then
    return
  end
  M.done_all({ { mark = mark, err = err } })
end

return M
