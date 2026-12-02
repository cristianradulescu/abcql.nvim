--- SQL NULL in result rows. `abcql-backend exec` writes a NULL cell as the text "NULL" and lists
--- where the real ones are (`nulls`, 0-based `[row, col]` pairs). `apply` turns those cells into
--- `vim.NIL`, so from then on a NULL is `vim.NIL` (or nil) and the text "NULL" is a value like any
--- other. A result is marked `typed_nulls` once that is done; history entries and responses from
--- before typed NULLs have no list, and get the old rule: every "NULL" text is NULL.
---@class abcql.db.Nulls
local Nulls = {}

--- @param cell any
--- @return boolean
function Nulls.is_null(cell)
  return cell == nil or cell == vim.NIL
end

--- A cell as text: "NULL" for SQL NULL
--- @param cell any
--- @return string
function Nulls.text(cell)
  if Nulls.is_null(cell) then
    return "NULL"
  end
  return tostring(cell)
end

--- Turn the NULL cells of `result.rows` into vim.NIL, in place, and mark the result typed.
--- @param result table QueryResult (or a response) with `rows`
--- @param nulls any The response's `nulls` list; anything else applies the old "NULL"-text rule
--- @return table result
function Nulls.apply(result, nulls)
  local rows = result.rows or {}
  if type(nulls) == "table" then
    for _, pair in ipairs(nulls) do
      local row = rows[pair[1] + 1]
      if row then
        row[pair[2] + 1] = vim.NIL
      end
    end
  else
    for _, row in ipairs(rows) do
      for i, cell in ipairs(row) do
        if cell == "NULL" then
          row[i] = vim.NIL
        end
      end
    end
  end
  result.typed_nulls = true
  return result
end

--- Make an untyped result (a history entry written before typed NULLs) typed, with the old rule
--- @param result table|nil
--- @return table|nil result
function Nulls.ensure(result)
  if type(result) == "table" and type(result.rows) == "table" and not result.typed_nulls then
    Nulls.apply(result, nil)
  end
  return result
end

return Nulls
