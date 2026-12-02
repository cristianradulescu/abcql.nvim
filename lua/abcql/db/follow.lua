--- Follow a foreign key from a result cell. The datasource's language server (`abcql/follow`)
--- finds the keys the cell's column belongs to, among the tables of the query that produced the
--- result, and builds the `SELECT * FROM ref_table WHERE ref_col = <value>` of the referenced row;
--- this module picks a key, runs that SELECT and renders the `K` popup preview.

---@class abcql.db.Follow
local Follow = {}

---@class abcql.FollowTarget
---@field label string `orders.customer_id → customers.id`
---@field database string Database of the referencing table
---@field table string Referencing table
---@field ref_database string Database of the referenced table
---@field ref_table string Referenced table
---@field columns string[] FK columns (composite keys keep all of them)
---@field ref_columns string[] Referenced columns, in the same order
---@field col_indices number[] 0-based result column of each FK column
---@field sql string|nil SELECT of the referenced row
---@field error string|nil Why there is no `sql` (a NULL key)

--- Ask the datasource's language server for the foreign keys of a result cell.
---@param datasource Datasource
---@param database string|nil Database the result's query ran in
---@param sql string|nil Query that produced the result
---@param results QueryResult
---@param row_idx number
---@param col_idx number
---@param callback fun(targets: abcql.FollowTarget[]|nil, err: string|nil) `nil, err` when the schema isn't loaded (or no server runs)
function Follow.targets(datasource, database, sql, results, row_idx, col_idx, callback)
  local row = results.rows and results.rows[row_idx]
  if not sql or sql == "" or not row or not results.headers[col_idx] then
    callback({}, nil)
    return
  end
  local params = {
    query = sql,
    database = database,
    headers = results.headers,
    column = col_idx - 1,
    row = row,
    -- NULL cells are vim.NIL (JSON null); the text 'NULL' is a value that can be followed
    typed_nulls = true,
  }
  require("abcql.lsp").request(datasource.name, "abcql/follow", params, function(err, result)
    if err then
      callback(nil, err)
    elseif type(result) ~= "table" or result.schema_status ~= "loaded" then
      callback(nil, "not loaded")
    else
      callback(type(result.targets) == "table" and result.targets or {}, nil)
    end
  end)
end

--- Cut a string to `width` display cells, ending it with `…` when something was dropped
---@param text string
---@param width number
---@return string
local function truncate(text, width)
  if vim.fn.strdisplaywidth(text) <= width then
    return text
  end
  local kept, used = {}, 0
  for i = 0, vim.fn.strchars(text) - 1 do
    local char = vim.fn.strcharpart(text, i, 1)
    local char_width = vim.fn.strdisplaywidth(char)
    if used + char_width > width - 1 then
      break
    end
    table.insert(kept, char)
    used = used + char_width
  end
  return table.concat(kept) .. "…"
end

--- Lines describing a referenced row: a `→ label` heading, then one aligned `column  value`
--- pair per column (multi-line values folded onto one line, values cut so a line fits `width`)
---@param target abcql.FollowTarget
---@param result QueryResult|nil
---@param err string|nil
---@param width number Display width a line may take
---@return string[] lines
---@return { line: number, col_start: number, col_end: number }[] names Byte range of each column name (1-based line in `lines`)
function Follow.preview_lines(target, result, err, width)
  local lines, names = { "→ " .. target.label }, {}
  if err then
    table.insert(lines, "  " .. (err:gsub("\n", " ")))
    return lines, names
  end
  local row = result and result.rows and result.rows[1]
  if not row then
    table.insert(lines, "  (no referenced row found)")
    return lines, names
  end
  local name_width = 0
  for i = 1, #result.headers do
    name_width = math.max(name_width, vim.fn.strdisplaywidth(result.headers[i]))
  end
  -- "  name  value", keeping a few cells for the value even next to a very long name
  local value_width = math.max(width - name_width - 4, 10)
  for i = 1, #result.headers do
    local header = result.headers[i]
    local value = row[i]
    value = require("abcql.db.nulls").text(value)
    value = truncate((value:gsub("\r?\n", " ↵ ")), value_width)
    local pad = string.rep(" ", name_width - vim.fn.strdisplaywidth(header))
    table.insert(lines, "  " .. header .. pad .. "  " .. value)
    table.insert(names, { line = #lines, col_start = 2, col_end = 2 + #header })
  end
  return lines, names
end

--- Fetch the rows the foreign keys of a result cell point at, for the cell popup. Silent:
--- nothing is reported when the schema isn't loaded, the column is no foreign key or the key is
--- NULL. `callback` gets the preview lines (and column name ranges, see `preview_lines`) of
--- each key as its query returns.
---@param datasource Datasource
---@param database string|nil Database the result's query ran in
---@param sql string|nil Query that produced the result
---@param results QueryResult
---@param row_idx number
---@param col_idx number
---@param width number Display width a preview line may take
---@param callback fun(lines: string[], names: { line: number, col_start: number, col_end: number }[])
function Follow.preview(datasource, database, sql, results, row_idx, col_idx, width, callback)
  Follow.targets(datasource, database, sql, results, row_idx, col_idx, function(targets)
    for _, target in ipairs(targets or {}) do
      local preview_sql = target.sql
      if preview_sql and preview_sql ~= vim.NIL then
        local Query = require("abcql.db.query")
        local function show(result, err)
          callback(Follow.preview_lines(target, result, err, width))
        end
        -- With a transaction open the preview must see its uncommitted rows, which only the
        -- session's connection can.
        local bufnr = require("abcql.ui").get_editor_buf()
        if bufnr and require("abcql.db.session").in_transaction(bufnr, datasource) then
          local request, request_err = datasource.adapter:build_backend_request(preview_sql, { max_rows = 1 })
          if not request then
            show(nil, request_err)
          else
            Query.execute_batch(bufnr, datasource, request, { { sql = preview_sql, max_rows = 1 } }, function(rows, err)
              show(rows and rows[1], err)
            end)
          end
        else
          Query.execute_async(datasource.adapter, preview_sql, show, { max_rows = 1 })
        end
      end
    end
  end)
end

--- Follow the foreign key of a result cell: run the SELECT of the referenced row through
--- `Query.run` (so it lands in history and `<C-o>` goes back). Asks which key to follow when
--- the column matches several.
---@param datasource Datasource
---@param database string|nil Database the result's query ran in
---@param sql string|nil Query that produced the result
---@param results QueryResult
---@param row_idx number
---@param col_idx number
function Follow.follow(datasource, database, sql, results, row_idx, col_idx)
  local function info(msg)
    vim.notify("abcql: " .. msg, vim.log.levels.INFO)
  end

  local header = results.headers[col_idx]
  Follow.targets(datasource, database, sql, results, row_idx, col_idx, function(targets)
    if not targets then
      info("schema of " .. datasource.name .. " is not loaded (attach a buffer or :AbcqlSchemaRefresh)")
      return
    end
    if #targets == 0 then
      info(string.format("%s is not a foreign key of the queried tables", header))
      return
    end

    local function run(target)
      if not target.sql or target.sql == vim.NIL then
        info(target.error ~= vim.NIL and target.error or "nothing to follow")
        return
      end
      -- A generated single-row SELECT, like the code action's browse
      require("abcql.db.query").run(
        target.sql,
        datasource,
        { confirm = false, bufnr = require("abcql.ui").get_editor_buf() }
      )
    end

    if #targets == 1 then
      run(targets[1])
      return
    end
    vim.ui.select(targets, {
      prompt = "Follow foreign key",
      format_item = function(target)
        return target.label
      end,
    }, function(choice)
      if choice then
        run(choice)
      end
    end)
  end)
end

return Follow
