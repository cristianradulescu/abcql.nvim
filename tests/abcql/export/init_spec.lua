-- The formatters are tested in Go (backend/internal/export); this checks the export flow: what is
-- sent to `abcql-backend export` and what happens with the answer.
local FORMATS = {
  { name = "csv", description = "comma-separated table, RFC 4180 quoting", extension = "csv", charwise = false },
  { name = "insert", description = "INSERT INTO statement", extension = "sql", charwise = false },
  { name = "markdown", description = "GitHub-style pipe table", extension = "md", charwise = false },
  { name = "tsv", description = "tab-separated table", extension = "tsv", charwise = false },
  { name = "update", description = "UPDATE per row", extension = "sql", charwise = false },
  { name = "values", description = "one comma-separated line", extension = "values", charwise = true },
}

describe("Export", function()
  local Fake = dofile("tests/helpers/fake_analyze.lua")
  local Export, Registry, Backend
  local original_call_sync
  local exports, response

  --- Stand-in for the backend: analyze through the fake, export answered with `response`
  local function call_sync(command, request, timeout)
    if command == "analyze" then
      return Fake.call_sync(command, request, timeout)
    end
    assert.are.equal("export", command)
    if request.op == "list" then
      return vim.deepcopy(FORMATS), nil
    end
    table.insert(exports, vim.deepcopy(request))
    if type(response) == "function" then
      return response(request)
    end
    return response, nil
  end

  before_each(function()
    Export = require("abcql.export")
    Registry = require("abcql.export.registry")
    Backend = require("abcql.backend")
    Registry.clear()
    Fake.reset()
    exports = {}
    response = { lines = { "id\tname", "1\ta" }, extension = "tsv", charwise = false }
    original_call_sync = Backend.call_sync
    Backend.call_sync = call_sync
  end)

  after_each(function()
    Backend.call_sync = original_call_sync
    Registry.clear()
  end)

  local results = { headers = { "id", "name" }, rows = { { "1", "a" }, { "2", vim.NIL } } }

  it("sends the format, rows and context to the backend", function()
    response = { lines = { "x" }, extension = "sql" }
    Export.export("update", results, {
      clipboard = true,
      context = { table = "users", engine = "mysql", key_indices = { 1, 2 } },
    })
    assert.are.same({
      format = "update",
      headers = { "id", "name" },
      rows = { { "1", "a" }, { "2", vim.NIL } },
      engine = "mysql",
      table = "users",
      typed_nulls = false,
      key_columns = { 0, 1 },
    }, exports[1])
  end)

  it("says when the result's NULLs are typed, and slices keep that", function()
    response = { lines = { "x" }, extension = "csv" }
    local typed = { headers = { "id" }, rows = { { "NULL" }, { vim.NIL } }, typed_nulls = true }
    Export.export("csv", typed, { clipboard = true })
    assert.is_true(exports[1].typed_nulls)
    local target = { col = 1, row = typed.rows[1] }
    for _, scope in ipairs({ "cell", "row", "column" }) do
      assert.is_true(Export.slice(typed, scope, target).typed_nulls, scope)
    end
  end)

  it("copies the lines to the clipboard registers instead of writing a file", function()
    local cwd_before = vim.fn.glob(vim.fn.getcwd() .. "/query_*.tsv", false, true)
    local res = Export.export("tsv", results, { clipboard = true })
    assert.is_true(res.success)
    assert.is_true(res.clipboard)
    assert.is_nil(res.filepath)
    assert.are.equal(2, res.lines)
    assert.are.equal("id\tname\n1\ta\n", vim.fn.getreg('"'))
    assert.are.equal("V", vim.fn.getregtype('"'))
    assert.are.same(cwd_before, vim.fn.glob(vim.fn.getcwd() .. "/query_*.tsv", false, true))
  end)

  it("pastes a charwise or one-line export inline", function()
    response = { lines = { "1, 2" }, extension = "values", charwise = true }
    Export.export("values", results, { clipboard = true })
    assert.are.equal("1, 2", vim.fn.getreg('"'))
    assert.are.equal("v", vim.fn.getregtype('"'))
  end)

  it("names the file with the format's extension", function()
    local dir = vim.fn.tempname()
    vim.fn.mkdir(dir, "p")
    local cwd = vim.fn.getcwd()
    vim.cmd.cd(dir)
    response = { lines = { "| a |" }, extension = "md" }
    local md = Export.export("markdown", results)
    vim.cmd.cd(cwd)
    assert.is_true(md.success)
    assert.is_truthy(md.filepath:match("^" .. vim.pesc(dir) .. "/query_%d+_%d+%.md$"))
    assert.are.same({ "| a |" }, vim.fn.readfile(md.filepath))
  end)

  it("reports unknown formats without calling the backend, and formatting errors", function()
    local res = Export.export("nope", results, { clipboard = true })
    assert.is_false(res.success)
    assert.are.equal(
      "Unknown export format 'nope'. Available formats: csv, insert, markdown, tsv, update, values",
      res.error
    )
    assert.are.equal(0, #exports)

    response = function()
      return nil, "No non-NULL values"
    end
    res = Export.export("values", results, { clipboard = true })
    assert.are.equal("Export formatting failed: No non-NULL values", res.error)
  end)

  it("reports a backend that can't list its formats", function()
    Backend.call_sync = function()
      return nil, 'abcql-backend 0.9.0 has no "export" command'
    end
    local res = Export.export("csv", results, { clipboard = true })
    assert.is_false(res.success)
    assert.are.equal('abcql-backend 0.9.0 has no "export" command', res.error)
    assert.are.same({}, Export.list_formats())
  end)

  describe("slice", function()
    local data = { headers = { "id", "name" }, rows = { { "1", "a" }, { "2", "b" } } }

    it("returns everything for scope all", function()
      assert.are.equal(data, Export.slice(data, "all"))
    end)

    it("takes the cell, row and column of the target", function()
      local target = { col = 2, row = data.rows[2] }
      assert.are.same({ headers = { "name" }, rows = { { "b" } } }, Export.slice(data, "cell", target))
      assert.are.same({ headers = data.headers, rows = { { "2", "b" } } }, Export.slice(data, "row", target))
      assert.are.same({ headers = { "name" }, rows = { { "a" }, { "b" } } }, Export.slice(data, "column", target))
    end)

    it("reports a missing target", function()
      assert.is_nil(Export.slice(data, "cell", { col = 1 }))
      assert.is_nil(Export.slice(data, "row", {}))
      assert.is_nil(Export.slice(data, "column", {}))
      assert.is_nil(Export.slice(data, "bogus"))
    end)
  end)

  --- Run export_current with the UI's results and display options stubbed
  local function export_current(format, display_opts, visible, select)
    local UI = require("abcql.ui")
    local og, od, os_ = UI.get_visible_results, UI.get_display_opts, vim.ui.select
    UI.get_visible_results = function()
      return visible or { headers = { "a" }, rows = { { "1" } } }
    end
    UI.get_display_opts = function()
      return display_opts or {}
    end
    if select then
      vim.ui.select = select
    end
    local ok, err = pcall(Export.export_current, format, { clipboard = true })
    UI.get_visible_results, UI.get_display_opts, vim.ui.select = og, od, os_
    assert(ok, err)
  end

  describe("format picker", function()
    it("shows each format with its description", function()
      local seen
      export_current(nil, nil, nil, function(items, opts)
        seen = vim.tbl_map(opts.format_item, items)
      end)
      assert.are.equal(#FORMATS, #seen)
      assert.is_truthy(seen[1]:match("^csv%s+comma%-separated table"))
    end)
  end)

  describe("source context", function()
    it("names the table when the query reads exactly one, with the datasource's engine", function()
      local datasource = { adapter = require("abcql.db.adapter.sqlite").new({}) }
      export_current("insert", { query = "SELECT a FROM users", datasource = datasource })
      assert.are.equal("users", exports[1].table)
      assert.are.equal("sqlite", exports[1].engine)
      assert.are.same({
        statements = { { text = "SELECT a FROM users", start_line = 1, start_col = 0, end_line = 1 } },
        auto_limit = 0,
      }, Fake.requests[1])
    end)

    it("uses the tables a run analysed instead of analysing again", function()
      export_current("insert", { query = "SELECT a FROM users", sent_query = "x", tables = { "orders" } })
      assert.are.equal("orders", exports[1].table)
      assert.is_nil(exports[1].engine)
      assert.are.equal(0, #Fake.requests)
    end)

    it("analyses the SQL as sent when no tables came with the result", function()
      export_current("insert", { query = "SELECT a FROM users", sent_query = "SELECT a FROM accounts LIMIT 5" })
      assert.are.equal("SELECT a FROM accounts LIMIT 5", Fake.requests[1].statements[1].text)
    end)

    it("sends no table for joins", function()
      export_current("insert", { query = "SELECT a FROM users u JOIN orders o ON o.uid = u.id" })
      assert.is_nil(exports[1].table)
    end)
  end)

  describe("update WHERE column", function()
    it("asks for the WHERE column", function()
      local prompts = {}
      export_current(
        "update",
        { query = "SELECT * FROM users" },
        { headers = { "id", "name" }, rows = { { "1", "x" } } },
        function(items, opts, cb)
          table.insert(prompts, opts.prompt)
          cb(items[1], 1)
        end
      )
      assert.are.same({ "WHERE column:" }, prompts)
      assert.are.same({ 0 }, exports[1].key_columns)
    end)

    it("picks several WHERE columns one at a time until Done", function()
      local offered = {}
      local answers = { 1, 3, 0 } -- a, then c, then Done
      export_current(
        "update",
        { query = "SELECT * FROM t" },
        { headers = { "a", "b", "c", "d" }, rows = { { "1", "2", "3", "4" } } },
        function(items, opts, cb)
          table.insert(offered, vim.tbl_map(opts.format_item, items))
          cb(answers[#offered], 0)
        end
      )
      assert.are.same({ "a", "b", "c", "d" }, offered[1])
      assert.are.same({ "b", "c", "d", "[Done]" }, offered[2])
      assert.are.same({ "b", "d", "[Done]" }, offered[3])
      assert.are.same({ 0, 2 }, exports[1].key_columns)
    end)

    it("stops asking once only one column is left to update", function()
      local calls = 0
      export_current(
        "update",
        { query = "SELECT * FROM t" },
        { headers = { "a", "b", "c" }, rows = { { "1", "2", "3" } } },
        function(items, _, cb)
          calls = calls + 1
          cb(items[1], 1)
        end
      )
      assert.are.equal(2, calls)
      assert.are.same({ 0, 1 }, exports[1].key_columns)
    end)

    it("exports nothing when the picker is cancelled", function()
      export_current("update", {}, { headers = { "id", "name" }, rows = { { "1", "x" } } }, function(_, _, cb)
        cb(nil, nil)
      end)
      assert.are.equal(0, #exports)
    end)
  end)
end)

-- End to end through the real `abcql-backend export`; needs `make build`.
local backend_path = vim.fn.fnamemodify("bin/abcql-backend", ":p")
local describe_backend = vim.fn.executable(backend_path) == 1 and describe or pending

describe_backend("Export with abcql-backend", function()
  local Export = require("abcql.export")

  before_each(function()
    require("abcql.export.registry").clear()
  end)

  it("lists the backend's formats", function()
    assert.are.same({ "csv", "insert", "json", "markdown", "rows", "tsv", "update", "values" }, Export.list_formats())
  end)

  it("formats every format", function()
    local data = { headers = { "id", 'na"me' }, rows = { { "1", "O'Brien" }, { "2", vim.NIL } } }
    local function copy(format, context)
      local res = Export.export(format, data, { clipboard = true, context = context })
      assert.is_true(res.success, res.error)
      return vim.fn.getreg('"')
    end
    assert.are.equal('id,"na""me"\n1,O\'Brien\n2,\n', copy("csv"))
    assert.are.equal("'1', 'O''Brien', '2'", copy("values"))
    assert.are.same(
      { { id = "1", ['na"me'] = "O'Brien" }, { id = "2", ['na"me'] = vim.NIL } },
      vim.json.decode(copy("json"))
    )
    assert.are.equal(
      "UPDATE `users` SET `na\"me` = 'O''Brien' WHERE `id` = 1;\nUPDATE `users` SET `na\"me` = NULL WHERE `id` = 2;\n",
      copy("update", { table = "users", engine = "mysql", key_indices = { 1 } })
    )
    assert.are.equal(
      'INSERT INTO "t" ("id", "na""me")',
      vim.split(copy("insert", { table = "t", engine = "sqlite" }), "\n")[1]
    )
  end)

  it("exports the text 'NULL' as text when NULLs are typed", function()
    local data = { headers = { "id", "v" }, rows = { { "1", "NULL" }, { "2", vim.NIL } }, typed_nulls = true }
    local function copy(format, context)
      local res = Export.export(format, data, { clipboard = true, context = context })
      assert.is_true(res.success, res.error)
      return vim.fn.getreg('"')
    end
    assert.are.same({ { id = "1", v = "NULL" }, { id = "2", v = vim.NIL } }, vim.json.decode(copy("json")))
    assert.are.equal("id,v\n1,NULL\n2,NULL\n", copy("csv"))
    assert.are.equal(
      "INSERT INTO `t` (`id`, `v`)\nVALUES\n  (1, 'NULL'),\n  (2, NULL);\n",
      copy("insert", { table = "t", engine = "mysql" })
    )
  end)
end)
