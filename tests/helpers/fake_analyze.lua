--- A stand-in for `abcql-backend analyze` in Lua specs, so they don't need the built binary.
---
--- The real analysis is tested in Go (backend/internal/sqltext, backend/analyze_test.go); specs
--- only need plausible facts to test the Lua policy built on them. This one splits on `;` (no
--- quotes, block comments or multi-line statements; a `--` comment only makes a statement blank)
--- and derives each fact from the first word or a plain substring check. `Fake.facts[text]`
--- overrides any fact of a statement with that text.
---
--- Usage: `local Fake = dofile("tests/helpers/fake_analyze.lua")`, then put `Fake.call_sync`
--- in place of `require("abcql.backend").call_sync`; `Fake.requests` records every request.
local Fake = { facts = {}, requests = {} }

local READS = { SELECT = true, SHOW = true, DESCRIBE = true, EXPLAIN = true, WITH = true, USE = true }
local SCHEMA = { CREATE = true, ALTER = true, DROP = true, RENAME = true }
local COMMITS = { BEGIN = true, START = true, CREATE = true, ALTER = true, DROP = true, TRUNCATE = true, LOCK = true }

function Fake.reset()
  Fake.facts = {}
  Fake.requests = {}
end

--- The danger of one `;`-separated part, if any
local function danger_of(part)
  local keyword, rest = part:match("^%s*(%a+)%s+(.-)%s*$")
  keyword = keyword and keyword:upper()
  if keyword == "TRUNCATE" then
    local tbl = rest:gsub("^[Tt][Aa][Bb][Ll][Ee]%s+", "")
    return { keyword = keyword, table = tbl, pos = 1, message = "TRUNCATE removes every row in " .. tbl }
  end
  if (keyword == "UPDATE" or keyword == "DELETE") and not part:lower():find("where", 1, true) then
    local tbl = keyword == "UPDATE" and rest:match("^(%S+)") or rest:match("^[Ff][Rr][Oo][Mm]%s+(%S+)")
    return {
      keyword = keyword,
      table = tbl,
      pos = 1,
      message = string.format("%s without WHERE affects every row in %s", keyword, tbl),
    }
  end
  return nil
end

--- Names after FROM/JOIN/INTO/UPDATE, without qualifiers or backticks, each once
local function tables_of(text)
  local words = vim.split(vim.trim(text), "%s+")
  local tables, seen = {}, {}
  for i, word in ipairs(words) do
    local upper = word:upper()
    local ref = words[i + 1]
    if ref and (upper == "FROM" or upper == "JOIN" or upper == "INTO" or upper == "UPDATE") then
      local name = (ref:match("([%w_]+)`?$"))
      if name and not seen[name:lower()] then
        seen[name:lower()] = true
        table.insert(tables, name)
      end
    end
  end
  return tables
end

--- Facts of one statement
local function analyze_statement(stmt, auto_limit)
  local text = stmt.text
  local first = text:match("^%s*%(*%s*([%a_]+)")
  first = first and first:upper()
  local facts = {
    text = text,
    start_line = stmt.start_line,
    start_col = stmt.start_col,
    end_line = stmt.end_line,
    first_keyword = first,
    is_write = first ~= nil and not READS[first],
    schema_change = first ~= nil and SCHEMA[first] == true,
    limit = { sql = text },
    tables = tables_of(text),
  }
  if first and COMMITS[first] and not text:lower():find("temporary", 1, true) then
    facts.implicit_commit = first
  end
  if first == "SELECT" and not text:find(";", 1, true) then
    if text:lower():find("%f[%a]limit%f[%A]") then
      facts.limit.status = "explicit"
    elseif auto_limit > 0 then
      facts.limit = { status = "added", sql = text .. " LIMIT " .. auto_limit }
    end
  end
  for part in (text .. ";"):gmatch("([^;]*);") do
    facts.dangerous = danger_of(part)
    if facts.dangerous then
      break
    end
  end
  return vim.tbl_extend("force", facts, Fake.facts[text] or {})
end

--- Split text into one-line statements on `;`
local function split(text)
  local statements = {}
  local n = 0
  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    n = n + 1
    local start = 1
    while true do
      local semi = line:find(";", start, true)
      local piece = line:sub(start, (semi or (#line + 1)) - 1)
      local body = vim.trim(piece)
      if body ~= "" then
        local lead = #piece:match("^%s*")
        table.insert(statements, { text = body, start_line = n, start_col = start - 1 + lead, end_line = n })
      end
      if not semi then
        break
      end
      start = semi + 1
    end
  end
  return statements
end

--- Drop-in for `Backend.call_sync` that answers `analyze`
function Fake.call_sync(command, request)
  assert(command == "analyze", "unexpected backend command " .. tostring(command))
  table.insert(Fake.requests, vim.deepcopy(request))
  local statements = {}
  for _, stmt in ipairs(request.statements or split(request.text or "")) do
    if vim.trim((stmt.text:gsub("%-%-[^\n]*", ""))) ~= "" then
      table.insert(statements, analyze_statement(stmt, request.auto_limit or 0))
    end
  end
  local response = { statements = statements }
  if request.cursor then
    for i, stmt in ipairs(statements) do
      if request.cursor.line <= stmt.end_line then
        response.cursor_index = i - 1
        break
      end
    end
  end
  return response, nil
end

return Fake
