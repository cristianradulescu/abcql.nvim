--- Database error messages: the code and SQLSTATE a driver error carries, and where in the
--- statement it points. Pure functions, no I/O.
---@class abcql.db.Errors
local M = {}

---@class abcql.db.ParsedError
---@field code number|nil Server error number (MySQL's 1327)
---@field sqlstate string|nil SQLSTATE ("42000")
---@field message string The message without the "Error N (S): " part

--- Split a backend error into its server code, SQLSTATE and message. go-sql-driver writes
--- "Error 1327 (42000): Undeclared variable: z" (or "Error 1327: ..." without a SQLSTATE); a
--- prefix such as "cancelled: " is kept in front of the message. Any other text is the message.
--- @param err string
--- @return abcql.db.ParsedError
function M.parse(err)
  local text = tostring(err or "")
  local s, e, code, sqlstate = text:find("Error (%d+) %((%w+)%): ")
  if not s then
    s, e, code = text:find("Error (%d+): ")
  end
  if not s then
    return { message = text }
  end
  return { code = tonumber(code), sqlstate = sqlstate, message = text:sub(1, s - 1) .. text:sub(e + 1) }
end

--- Characters that continue an identifier (a name match must not touch them)
local function is_word_char(c)
  return c ~= "" and c:match("[%w_$]") ~= nil
end

--- 1-based byte offsets of every whole-word, case-insensitive occurrence of `name` in `text`
--- @param text string
--- @param name string
--- @return number[]
local function word_positions(text, name)
  local found = {}
  local haystack, needle = text:lower(), name:lower()
  local init = 1
  while true do
    local s, e = haystack:find(needle, init, true)
    if not s then
      return found
    end
    if not is_word_char(text:sub(s - 1, s - 1)) and not is_word_char(text:sub(e + 1, e + 1)) then
      table.insert(found, s)
    end
    init = s + 1
  end
end

--- 0-based line and byte column of a 1-based byte offset in `text`
--- @param text string
--- @param offset number
--- @return number line, number col
local function line_col(text, offset)
  local before = text:sub(1, offset - 1)
  local line = select(2, before:gsub("\n", ""))
  local last_nl = before:match(".*()\n")
  return line, last_nl and (offset - last_nl - 1) or (offset - 1)
end

--- Names an error message is about, as patterns over the message: the capture is looked for in
--- the statement. A qualified name (db.table, table.column) is looked for by its last part.
local NAME_PATTERNS = {
  "^Undeclared variable: ([%w_$]+)",
  "^Unknown column '([^']+)'",
  "^Table '([^']+)' doesn't exist",
  "^Unknown table '([^']+)'",
  "^FUNCTION ([%w_$.]+) does not exist",
  "^PROCEDURE ([%w_$.]+) does not exist",
  "^Unknown database '([^']+)'",
}

---@class abcql.db.ErrorSpot
---@field line number 0-based line within the statement text
---@field col number 0-based byte column on that line
---@field length number Bytes the error covers (at least 1)

--- Where in a statement an error points, when the message says so unambiguously: MySQL's
--- "... near 'z' at line 1" (the line is the statement's), or a name it reports (unknown
--- column, undeclared variable, missing table...) that occurs exactly once in the statement.
--- @param message string The error message (see parse)
--- @param text string The statement as sent
--- @return abcql.db.ErrorSpot|nil
function M.locate(message, text)
  if not text or text == "" then
    return nil
  end

  local near, at_line = message:match("near '(.*)' at line (%d+)$")
  if near then
    local lines = vim.split(text, "\n", { plain = true })
    local n = tonumber(at_line)
    if near == "" then
      -- The statement ended too early: point at its end
      local last = lines[#lines]
      return { line = #lines - 1, col = math.max(#last - 1, 0), length = 1 }
    end
    if not lines[n] then
      return nil
    end
    -- The snippet starts on line n; MySQL cuts it at 80 characters, so its first line is enough
    local snippet = near:match("^[^\n]*")
    local col = snippet ~= "" and lines[n]:find(snippet, 1, true)
    if not col then
      return nil
    end
    local token = snippet:match("^[^%s]+") or snippet
    return { line = n - 1, col = col - 1, length = #token }
  end

  for _, pattern in ipairs(NAME_PATTERNS) do
    local name = message:match(pattern)
    if name then
      name = name:match("([^.]+)$") or name
      local found = word_positions(text, name)
      if #found ~= 1 then
        return nil
      end
      local l, c = line_col(text, found[1])
      return { line = l, col = c, length = #name }
    end
  end
  return nil
end

return M
