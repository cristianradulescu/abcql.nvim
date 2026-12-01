--- SQL analysis by the backend (`abcql-backend analyze`): statement splitting, classification,
--- the dangerous-statement lint, implicit-commit detection, auto-LIMIT and table names. The backend
--- reports facts; `abcql.db.query` decides what to do with them (readonly, prompts).
---@class abcql.db.Analysis
local M = {}

--- How long (ms) an analysis may take before it is reported as an error
M.TIMEOUT_MS = 2000

---@class abcql.DangerousStatement
---@field keyword "UPDATE"|"DELETE"|"TRUNCATE"
---@field table string|nil Target table, when it could be determined
---@field pos number 1-indexed byte offset of the keyword in the statement
---@field message string Human-readable explanation

---@class abcql.AnalyzedStatement : abcql.Statement
---@field first_keyword string|nil Uppercased first keyword (leading comments skipped)
---@field is_write boolean Anything but a plain read (SELECT, SHOW, DESCRIBE, ...)
---@field schema_change boolean CREATE, ALTER, DROP or RENAME
---@field implicit_commit string|nil Keyword by which it commits an open transaction
---@field dangerous abcql.DangerousStatement|nil First statement in `text` that affects every row
---@field limit { status: "added"|"explicit"|nil, sql: string } What auto-LIMIT does; `sql` is what to send
---@field tables string[] Tables read or written (FROM/JOIN/INTO/UPDATE), without qualifiers or CTEs
---@field auto_limit number The auto-LIMIT `limit` was computed with (0 = disabled)

---@class abcql.Analysis
---@field statements abcql.AnalyzedStatement[] Empty when the input was blank
---@field cursor_index number|nil 1-based index of the statement under the cursor

--- Run an analysis. Every fact of a statement derives from its `text` alone.
--- @param request { text?: string, statements?: abcql.Statement[], cursor?: { line: number, col: number }, auto_limit?: number }
--- `text` is split by the backend unless pre-split `statements` (tree-sitter) are given; blank ones are dropped.
--- @return abcql.Analysis|nil analysis
--- @return string|nil err
function M.run(request)
  local response, err = require("abcql.backend").call_sync("analyze", request, M.TIMEOUT_MS)
  if not response then
    return nil, err
  end
  local statements = type(response.statements) == "table" and response.statements or {}
  for _, stmt in ipairs(statements) do
    stmt.auto_limit = request.auto_limit or 0
    stmt.tables = stmt.tables or {}
  end
  return {
    statements = statements,
    cursor_index = type(response.cursor_index) == "number" and response.cursor_index + 1 or nil,
  },
    nil
end

--- Positions and text of statements, as a request's pre-split `statements`.
--- @param statements abcql.Statement[]
--- @return abcql.Statement[]
local function presplit(statements)
  return vim.tbl_map(function(s)
    return { text = s.text, start_line = s.start_line, start_col = s.start_col, end_line = s.end_line }
  end, statements)
end

--- Analyse a piece of SQL as one statement, exactly as written.
--- @param sql string
--- @param auto_limit number
--- @return abcql.AnalyzedStatement|nil stmt nil when `sql` is blank (then `err` is nil too)
--- @return string|nil err
function M.statement(sql, auto_limit)
  local analysis, err = M.run({
    statements = { { text = sql, start_line = 1, start_col = 0, end_line = 1 } },
    auto_limit = auto_limit,
  })
  if not analysis then
    return nil, err
  end
  return analysis.statements[1], nil
end

--- The statements analysed with `auto_limit`: returned as they are when they already were,
--- analysed again (keeping their positions) otherwise.
--- @param statements abcql.AnalyzedStatement[]
--- @param auto_limit number
--- @return abcql.AnalyzedStatement[]|nil statements
--- @return string|nil err
function M.with_limit(statements, auto_limit)
  local current = true
  for _, stmt in ipairs(statements) do
    if stmt.auto_limit ~= auto_limit then
      current = false
      break
    end
  end
  if current then
    return statements, nil
  end
  local analysis, err = M.run({ statements = presplit(statements), auto_limit = auto_limit })
  if not analysis then
    return nil, err
  end
  return analysis.statements, nil
end

--- Tables a query reads or writes, over its whole text (it may hold several statements).
--- @param sql string
--- @return string[] tables Empty when the analysis failed
function M.tables(sql)
  local stmt = M.statement(sql, 0)
  return stmt and stmt.tables or {}
end

return M
