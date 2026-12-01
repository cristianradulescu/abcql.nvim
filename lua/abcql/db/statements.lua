--- Tree-sitter statement splitting.
---
--- SQL text analysis (splitting, classification, lint) lives in the backend (`abcql-backend
--- analyze`, abcql.db.analysis) and in the language server (`abcql-backend lsp`). What stays here
--- is `split_treesitter`: when a tree-sitter `sql` parser is installed and parses the buffer
--- without errors, its statement ranges are sent to the backend pre-split (the backend is
--- cgo-free and can't run tree-sitter itself).
---@class abcql.db.Statements
local M = {}

---@class abcql.Statement
---@field text string Statement text without the trailing semicolon
---@field start_line number 1-indexed first line of the statement
---@field start_col number 0-based byte column where the statement starts on start_line
---@field end_line number 1-indexed last line of the statement

--- Whether a statement contains only whitespace and comments.
--- @param sql string
--- @return boolean
local function is_blank(sql)
  local s = sql
  while true do
    local before = s
    s = s:gsub("^%s+", "")
    s = s:gsub("^%-%-[^\n]*\n?", "")
    s = s:gsub("^#[^\n]*\n?", "")
    s = s:gsub("^/%*.-%*/", "")
    if s == before then
      return s == ""
    end
  end
end

--- Try to split the buffer with tree-sitter. Returns nil when no `sql`
--- parser is available, the parse tree contains errors or it holds no statement.
--- @param bufnr number
--- @return abcql.Statement[]|nil
function M.split_treesitter(bufnr)
  if not (vim.treesitter and vim.treesitter.language and vim.treesitter.language.add) then
    return nil
  end

  -- language.add raises on some versions and returns nil on others when there is no parser
  local loaded, added = pcall(vim.treesitter.language.add, "sql")
  if not loaded or not added then
    return nil
  end

  local ok, parser = pcall(vim.treesitter.get_parser, bufnr, "sql", { error = false })
  if not ok or not parser then
    return nil
  end

  local trees = parser:parse()
  local root = trees and trees[1] and trees[1]:root()
  if not root or root:has_error() then
    return nil
  end

  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local statements = {}
  for node in root:iter_children() do
    if node:type() == "statement" then
      local sr, sc, er, ec = node:range()
      local chunk = {}
      for l = sr + 1, er + 1 do
        table.insert(chunk, lines[l] or "")
      end
      if ec == 0 and #chunk > 1 then
        table.remove(chunk)
        er = er - 1
      else
        chunk[#chunk] = chunk[#chunk]:sub(1, ec)
      end
      -- Several statements may share a line: keep only this node's columns.
      chunk[1] = chunk[1]:sub(sc + 1)
      local text = table.concat(chunk, "\n"):gsub(";%s*$", ""):gsub("%s+$", "")
      if not is_blank(text) then
        table.insert(statements, { text = text, start_line = sr + 1, start_col = sc, end_line = er + 1 })
      end
    end
  end

  if #statements == 0 then
    return nil
  end
  return statements
end

return M
