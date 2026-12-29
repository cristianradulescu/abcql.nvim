describe("UI", function()
  local UI
  local original_notify
  local original_select

  local function sql_buffer()
    local buf = vim.api.nvim_create_buf(true, false)
    vim.bo[buf].filetype = "sql"
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "select 1;" })
    vim.api.nvim_set_current_buf(buf)
    return buf
  end

  local function results_lines()
    local buf = vim.fn.bufnr("[abcql] Query Results")
    return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  end

  --- Winbar of the results window (the summary lives there, right-aligned)
  local function results_winbar()
    return vim.wo[vim.fn.bufwinid(vim.fn.bufnr("[abcql] Query Results"))].winbar
  end

  --- The results winbar as displayed: highlight, truncation and alignment items removed
  local function plain_winbar()
    return (results_winbar():gsub("%%#[%w_]+#", ""):gsub("%%%*", ""):gsub("%%[<=]", ""))
  end

  --- Virtual lines of the results buffer: { line (0-indexed), texts (one per virtual line) }
  local function virtual_lines()
    local buf = vim.fn.bufnr("[abcql] Query Results")
    local ns = require("abcql.ui.highlights").ns
    local out = {}
    for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
      if mark[4].virt_lines then
        local texts = {}
        for _, chunks in ipairs(mark[4].virt_lines) do
          table.insert(
            texts,
            table.concat(vim.tbl_map(function(c)
              return c[1]
            end, chunks))
          )
        end
        table.insert(out, { mark[2], texts })
      end
    end
    return out
  end

  local function output_lines()
    local buf = vim.fn.bufnr("[abcql] Query Output")
    return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  end

  --- The result's summary (status chip text, view chips, LIMIT, duration), as the winbar shows it
  local function summary()
    return UI.summary()
  end

  before_each(function()
    original_notify = vim.notify
    original_select = vim.ui.select
    vim.notify = function() end

    package.loaded["abcql.ui"] = nil
    package.loaded["abcql.ui.tree"] = nil
    require("abcql.ui.output_log").clear()
    package.loaded["abcql.config"] = nil
    package.loaded["abcql.db"] = nil
    require("abcql.config").setup({ datasources = { dev = "mysql://u:p@localhost:3306/shop" } })
    UI = require("abcql.ui")
    vim.cmd("only")
    sql_buffer()
  end)

  after_each(function()
    pcall(UI.close)
    vim.notify = original_notify
    vim.ui.select = original_select
    vim.cmd("only")
  end)

  describe("open", function()
    it("uses the current SQL buffer as the editor and shows results", function()
      UI.open()
      assert.is_true(UI.is_valid())
      assert.is_true(UI.results_visible())
      assert.is_false(UI.tree_visible())
    end)

    it("prompts before creating a scratch editor for non-SQL buffers", function()
      vim.bo.filetype = "text"
      local prompted = false
      vim.ui.select = function(_, _, on_choice)
        prompted = true
        on_choice("Yes")
      end
      UI.open()
      assert.is_true(prompted)
      assert.is_true(UI.is_valid())
    end)
  end)

  describe("toggle_results", function()
    it("survives a hide/show round trip", function()
      UI.open()
      UI.toggle_results()
      assert.is_false(UI.results_visible())
      assert.has_no.errors(UI.toggle_results)
      assert.is_true(UI.results_visible())
    end)

    it("re-opens the panel when new results arrive while hidden", function()
      UI.open()
      UI.toggle_results()
      assert.has_no.errors(function()
        UI.display({ headers = { "a" }, rows = { { "1" } }, row_count = 1, query_type = "select" })
      end)
      assert.is_true(UI.results_visible())
      assert.are.same({ "a" }, UI.get_current_results().headers)
    end)
  end)

  describe("display", function()
    it("renders a minimal table, the summary in the winbar", function()
      UI.open()
      UI.display({ headers = { "id", "name" }, rows = { { "1", "x" } }, row_count = 1, duration_ms = 12 })
      local lines = results_lines()
      assert.are.same({ "    id  name ", "    ──────── ", " 1   1  x    " }, lines)
      assert.are.equal("1 row • 12ms", summary())
      -- the status chip: glyph and row count on the chip background, then the duration's chip
      assert.is_not_nil(results_winbar():find("%#AbcqlChip# %#AbcqlChipSuccess#✓", 1, true))
      assert.is_not_nil(results_winbar():find("%#AbcqlChip# %#AbcqlChipDuration#12ms%#AbcqlChip# ", 1, true))
      assert.is_not_nil(plain_winbar():find(" ✓ 1 row   12ms ", 1, true))
      -- the tabs are text, divided from the chips
      assert.is_not_nil(plain_winbar():find("^ Result  Output  │  ✓ 1 row "))
    end)

    it("draws borders with ui.table_style = 'boxed'", function()
      require("abcql.config").ui.table_style = "boxed"
      UI.open()
      UI.display({ headers = { "id", "name" }, rows = { { "1", "x" } }, row_count = 1 })
      local lines = results_lines()
      assert.are.equal(5, #lines)
      assert.is_not_nil(lines[1]:find("^   ┌"))
      assert.are.equal(" 1 │  1 │ x    │", lines[4])
      assert.is_not_nil(lines[5]:find("^   └"))
    end)

    it("numbers the rows as shown, in a gutter as wide as the loaded row count", function()
      UI.open()
      local rows = {}
      for i = 1, 10 do
        table.insert(rows, { tostring(100 - i) })
      end
      UI.display({ headers = { "n" }, rows = rows, row_count = 10 })
      local lines = results_lines()
      assert.are.equal("      n ", lines[1])
      assert.are.equal("  1  99 ", lines[3])
      assert.are.equal(" 10  90 ", lines[12])
      require("abcql.config").ui.row_numbers = false
      UI.display({ headers = { "n" }, rows = rows, row_count = 10 })
      assert.are.equal(" 99 ", results_lines()[3])
    end)

    it("flags truncated results in the winbar", function()
      UI.open()
      UI.display({ headers = { "id" }, rows = { { "1" } }, row_count = 1, truncated = true })
      assert.are.equal("1 row (max_rows limit)", summary())
      assert.is_not_nil(results_winbar():find("%#AbcqlChipTruncated# (max_rows limit)", 1, true))
    end)

    it("says when a history entry was saved without its rows", function()
      UI.open()
      UI.display({ headers = { "id", "customer_email_address" }, rows = {}, row_count = 25, rows_omitted = true })
      local text = table.concat(results_lines(), "\n")
      assert.is_not_nil(text:find("Rows not saved in history", 1, true))
      assert.are.equal("25 rows (not saved in history)", summary())
    end)

    it("drops the datasource, then the duration, from a narrow results winbar", function()
      UI.open()
      local ds = require("abcql.db").connectionRegistry:get_datasource("dev")
      local win = vim.fn.bufwinid(vim.fn.bufnr("[abcql] Query Results"))
      local result = { headers = { "id" }, rows = { { "1" } }, row_count = 1, duration_ms = 5, auto_limit = 1000 }
      UI.display(result, nil, { datasource = ds })
      assert.is_not_nil(plain_winbar():find(" ✓ 1 row   auto LIMIT   5ms ", 1, true))
      assert.is_not_nil(plain_winbar():find("dev/shop  g? keys ", 1, true))
      -- a window beside the results one, so it can be narrowed
      vim.api.nvim_win_call(win, function()
        vim.cmd("rightbelow vnew")
      end)
      vim.api.nvim_win_set_width(win, 63)
      UI.display(result, nil, { datasource = ds })
      assert.is_nil(plain_winbar():find("dev/shop", 1, true))
      assert.is_not_nil(plain_winbar():find("5ms", 1, true))
      vim.api.nvim_win_set_width(win, 51)
      UI.display(result, nil, { datasource = ds })
      assert.is_not_nil(plain_winbar():find(" ✓ 1 row ", 1, true))
      assert.is_nil(plain_winbar():find("5ms", 1, true))
      assert.is_not_nil(plain_winbar():find("auto LIMIT", 1, true))
    end)

    it("shows an added LIMIT in the winbar", function()
      UI.open()
      UI.display({ headers = { "id" }, rows = { { "1" } }, row_count = 1, auto_limit = 1000 })
      assert.are.equal("1 row • auto LIMIT", summary())
    end)

    it("shows the datasource and summary in the results winbar", function()
      UI.open()
      local ds = require("abcql.db").connectionRegistry:get_datasource("dev")
      UI.display(
        { headers = { "id" }, rows = {}, row_count = 0, duration_ms = 5 },
        nil,
        { query = "-- c\nselect  *\nfrom t", datasource = ds }
      )
      local results_win = vim.fn.bufwinid(vim.fn.bufnr("[abcql] Query Results"))
      local winbar = vim.wo[results_win].winbar
      assert.is_not_nil(winbar:find("dev/shop", 1, true))
      assert.is_nil(winbar:find("select", 1, true))
      assert.are.equal("0 rows • 5ms", summary())
      assert.is_not_nil(plain_winbar():find(" 0 rows   5ms ", 1, true))
      assert.is_not_nil(plain_winbar():find("dev/shop  g? keys ", 1, true))
    end)

    it("renders errors and clears stored results", function()
      UI.open()
      UI.display({ headers = { "a" }, rows = { { "1" } }, row_count = 1 })
      UI.display("boom")
      assert.is_nil(UI.get_current_results())
      assert.is_not_nil(table.concat(results_lines(), "\n"):find("boom", 1, true))
      assert.is_not_nil(results_winbar():find("%#AbcqlChipError#✗", 1, true))
    end)

    it("says OK for a statement without a result set", function()
      UI.open()
      UI.display({ query_type = "select", headers = {}, rows = {}, row_count = 0, duration_ms = 2 })
      assert.are.equal(" OK  the statement returned no result set", results_lines()[2])
      assert.are.equal("OK • 2ms", summary())
    end)

    it("shows which statement of a batch the result is in a chip", function()
      UI.open()
      UI.display(
        { query_type = "write", headers = {}, rows = {}, row_count = 0, affected_rows = 1 },
        nil,
        { batch_position = "statement 2 of 3" }
      )
      assert.is_not_nil(plain_winbar():find("≡ statement 2 of 3", 1, true))
    end)
  end)

  describe("output log", function()
    local OutputLog

    before_each(function()
      OutputLog = require("abcql.ui.output_log")
    end)

    local function output_win()
      return vim.fn.bufwinid(vim.fn.bufnr("[abcql] Query Output"))
    end

    local function show_output()
      local win = vim.fn.bufwinid(vim.fn.bufnr("[abcql] Query Results"))
      vim.api.nvim_set_current_win(win)
      vim.cmd("normal o")
      return win
    end

    it("says when nothing has run yet", function()
      UI.open()
      assert.are.same({ "-- no queries run yet in this session" }, output_lines())
    end)

    it("lists each statement of a run with its own outcome", function()
      UI.open()
      local ds = require("abcql.db").connectionRegistry:get_datasource("dev")
      local id = OutputLog.start({
        datasource = ds,
        statements = { { sql = "START TRANSACTION" }, { sql = "INSERT INTO t VALUES (1)" }, { sql = "COMMIT" } },
      })
      local running = output_lines()
      assert.is_not_nil(
        running[1]:find("^%-%- %d+%-%d+%-%d+ %d+:%d+:%d+[+-]%d%d:%d%d • dev/shop • 3 statements$"),
        running[1]
      )
      assert.are.equal("-- ⟳ running… (<C-c> cancel)", running[#running])

      OutputLog.finish(id, {
        results = {
          { query_type = "select", headers = {}, rows = {}, duration_ms = 1 },
          { query_type = "write", affected_rows = 1, duration_ms = 3 },
          { query_type = "select", headers = {}, rows = {}, duration_ms = 2 },
        },
      })
      assert.are.same({
        "START TRANSACTION",
        "-- ✓ OK • 1ms",
        "INSERT INTO t VALUES (1)",
        "-- ✓ 1 row affected • 3ms",
        "COMMIT",
        "-- ✓ OK • 2ms",
      }, vim.list_slice(output_lines(), 2))
    end)

    it("marks the failing statement and the ones after it", function()
      UI.open()
      OutputLog.add({ statements = { { sql = "SELECT 1" }, { sql = "SELEC 2" }, { sql = "SELECT 3" } } }, {
        results = { { headers = { "1" }, rows = { { "1" } }, auto_limit = 1000 } },
        err = "Error 1064 (42000): syntax",
        failed = 2,
      })
      assert.are.same({
        "SELECT 1",
        "-- ✓ 1 row • auto LIMIT 1000",
        "SELEC 2",
        "-- ✗ Error 1064 (42000): syntax",
        "SELECT 3",
        "-- – not run",
      }, vim.list_slice(output_lines(), 2))
    end)

    it("puts an error naming no statement after the whole batch", function()
      UI.open()
      OutputLog.add({ statements = { { sql = "SELECT 1" }, { sql = "SELECT 2" } } }, { err = "Query cancelled" })
      local output = output_lines()
      assert.are.same({ "SELECT 1", "SELECT 2", "-- ✗ Query cancelled" }, vim.list_slice(output, 2))
    end)

    it("keeps every run, newest last, separated by a blank line", function()
      UI.open()
      OutputLog.add({ statements = { { sql = "SELECT 1" } } }, { results = { { headers = { "1" }, rows = {} } } })
      OutputLog.add({ statements = { { sql = "SELECT 2" } } }, { err = "boom" })
      local output = output_lines()
      assert.are.equal(7, #output)
      assert.are.same({ "SELECT 1", "-- ✓ 0 rows", "" }, vim.list_slice(output, 2, 4))
      assert.are.same({ "SELECT 2", "-- ✗ boom" }, vim.list_slice(output, 6, 7))
    end)

    it("drops the oldest run beyond the cap", function()
      UI.open()
      local cap = OutputLog.MAX_ENTRIES
      OutputLog.MAX_ENTRIES = 2
      for i = 1, 3 do
        OutputLog.add({ statements = { { sql = "SELECT " .. i } } }, { results = { { headers = {} } } })
      end
      OutputLog.MAX_ENTRIES = cap
      local output = output_lines()
      assert.are.equal(2, #OutputLog.entries())
      assert.are.equal("SELECT 2", output[2])
      assert.are.equal("SELECT 3", output[#output - 1])
      assert.is_nil(vim.tbl_contains(output, "SELECT 1") or nil)
    end)

    it("cuts long SQL", function()
      UI.open()
      local lines = {}
      for i = 1, OutputLog.MAX_SQL_LINES + 10 do
        lines[i] = "line " .. i
      end
      OutputLog.add({ statements = { { sql = table.concat(lines, "\n") } } }, {})
      local output = output_lines()
      assert.are.equal(OutputLog.MAX_SQL_LINES + 1, #output)
      assert.are.equal("-- … 11 more lines", output[#output])
    end)

    it("follows new runs while the cursor is on the last line", function()
      UI.open()
      OutputLog.add({ statements = { { sql = "SELECT 1" } } }, {})
      local win = show_output()
      vim.api.nvim_win_set_cursor(win, { vim.api.nvim_buf_line_count(0), 0 })
      OutputLog.add({ statements = { { sql = "SELECT 2" } } }, {})
      assert.are.equal(vim.api.nvim_buf_line_count(0), vim.api.nvim_win_get_cursor(win)[1])
      vim.api.nvim_win_set_cursor(win, { 1, 0 })
      OutputLog.add({ statements = { { sql = "SELECT 3" } } }, {})
      assert.are.equal(1, vim.api.nvim_win_get_cursor(win)[1])
    end)

    it("survives closing and reopening the UI", function()
      UI.open()
      OutputLog.add({ statements = { { sql = "SELECT 1" } } }, {})
      UI.close()
      sql_buffer()
      UI.open()
      assert.are.equal("SELECT 1", output_lines()[2])
    end)

    it("opens the result of the statement under the cursor with <CR>", function()
      UI.open()
      local History = require("abcql.history")
      local original = History.go_to
      local asked
      History.go_to = function(id)
        asked = id
        return { id = id, query = "SELECT 1", result = { headers = { "x" }, rows = { { "7" } } } }, false
      end
      OutputLog.add(
        { statements = { { sql = "SELECT 1" } } },
        { results = { { headers = { "x" }, rows = { { "7" } } } }, history_ids = { "h1" } }
      )
      local win = show_output()
      vim.api.nvim_win_set_cursor(win, { 2, 0 })
      vim.fn.maparg("<CR>", "n", false, true).callback()
      History.go_to = original
      assert.are.equal("h1", asked)
      assert.are.equal("[abcql] Query Results", vim.fn.bufname(vim.api.nvim_win_get_buf(win)))
      assert.are.equal("7", UI.get_current_results().rows[1][1])
    end)

    it("gd jumps to the statement under the cursor", function()
      local buf = vim.api.nvim_get_current_buf()
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "select 1;", "  select 2;" })
      UI.open()
      OutputLog.add({
        statements = {
          { sql = "select 1", location = { bufnr = buf, line = 1, col = 0, text = "select 1" } },
          { sql = "select 2", location = { bufnr = buf, line = 2, col = 2, text = "select 2" } },
        },
      }, {})
      local win = show_output()
      vim.api.nvim_win_set_cursor(win, { 3, 0 })
      vim.fn.maparg("gd", "n", false, true).callback()
      assert.are.equal(buf, vim.api.nvim_get_current_buf())
      assert.are.same({ 2, 2 }, vim.api.nvim_win_get_cursor(0))
    end)

    it("opens on the statement of a result reached through history", function()
      UI.open()
      for i = 1, 2 do
        OutputLog.add(
          { statements = { { sql = "SELECT " .. i } } },
          { results = { { headers = {} } }, history_ids = { "h" .. i } }
        )
      end
      local History = require("abcql.history")
      local original = History.go_back
      History.go_back = function()
        return { id = "h1", query = "SELECT 1", result = { headers = { "a" }, rows = { { "1" } } } }
      end
      UI.history_back()
      History.go_back = original
      show_output()
      assert.are.equal("SELECT 1", vim.api.nvim_get_current_line())
      assert.is_nil(output_win() == -1 or nil)
    end)
  end)

  describe("error state", function()
    it("puts the error code in the status chip and the message on one bold line", function()
      UI.open()
      UI.display("Error 1146 (42S02): Table 'shop.nope' doesn't exist", nil, { query = "select 1 from nope" })
      assert.is_not_nil(plain_winbar():find("✗ Error 1146 (42S02)", 1, true))
      local lines = results_lines()
      assert.are.equal(" Table 'shop.nope' doesn't exist", lines[2])
      -- No statement in a buffer: no location, no gd
      assert.is_nil(table.concat(lines, "\n"):find("gd", 1, true))
      assert.is_not_nil(lines[#lines]:find("<C-o> previous result", 1, true))
    end)

    it("shows where the error points with a caret, and puts it on the editor line", function()
      local buf = vim.api.nvim_get_current_buf()
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "select 1;", "SELECT *", "  FROM t", "  LIMIT z;" })
      UI.open()
      UI.display("Error 1327 (42000): Undeclared variable: z", nil, {
        query = "SELECT *\n  FROM t\n  LIMIT z",
        location = { bufnr = buf, line = 2, col = 0, text = "SELECT *\n  FROM t\n  LIMIT z" },
      })
      local lines = results_lines()
      -- The buffer has no name
      local where = "[No Name]"
      local i = vim.fn.index(lines, " " .. where .. ":4:9   LIMIT z;") + 1
      assert.is_true(i > 0, vim.inspect(lines))
      assert.are.equal(string.rep(" ", #(" " .. where .. ":4:9   LIMIT ")) .. "^", lines[i + 1])
      assert.is_not_nil(lines[#lines]:find("gd go to statement", 1, true))

      local diagnostics = vim.diagnostic.get(buf, { namespace = require("abcql.ui.status").diagnostic_ns })
      assert.are.equal(1, #diagnostics)
      assert.are.same({ 3, 8, "Undeclared variable: z" }, {
        diagnostics[1].lnum,
        diagnostics[1].col,
        diagnostics[1].message,
      })
      require("abcql.ui.status").clear()
    end)

    it("gd jumps to where the error points", function()
      local buf = vim.api.nvim_get_current_buf()
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "select 1;", "select zz from t;" })
      UI.open()
      UI.display("Error 1054 (42S22): Unknown column 'zz' in 'field list'", nil, {
        location = { bufnr = buf, line = 2, col = 0, text = "select zz from t" },
      })
      local results_buf = vim.fn.bufnr("[abcql] Query Results")
      vim.api.nvim_set_current_win(vim.fn.bufwinid(results_buf))
      vim.fn.maparg("gd", "n", false, true).callback()
      assert.are.equal(buf, vim.api.nvim_get_current_buf())
      assert.are.same({ 2, 7 }, vim.api.nvim_win_get_cursor(0))
      require("abcql.ui.status").clear()
    end)
  end)

  describe("write state", function()
    it("shows the affected count, a warnings chip and one line per warning", function()
      UI.open()
      UI.display({
        query_type = "write",
        headers = {},
        rows = {},
        row_count = 0,
        affected_rows = 3,
        matched_rows = 3,
        changed_rows = 3,
        warnings = 1,
        warning_list = { { level = "Warning", code = 1265, message = "Data truncated for column 'gender' at row 2" } },
        duration_ms = 4,
      })
      assert.is_not_nil(plain_winbar():find("✓ 3 affected", 1, true))
      assert.is_not_nil(plain_winbar():find("⚠ 1 warning ", 1, true))
      local lines = results_lines()
      assert.are.equal(" 3 rows affected", lines[2])
      assert.are.equal(" ⚠ 1265  Data truncated for column 'gender' at row 2", lines[4])
    end)

    it("puts a replayed result's history position in its own chip", function()
      UI.open()
      UI.display(
        { query_type = "write", headers = {}, rows = {}, row_count = 0, affected_rows = 1 },
        nil,
        { history_position = "history 3/36" }
      )
      assert.is_not_nil(results_winbar():find("%#AbcqlChipHistory#↶%#AbcqlChip# history 3/36", 1, true))
    end)
  end)

  describe("cell popup", function()
    it("is sized to its content, with a short value in the title and the keys in the footer", function()
      UI.open()
      UI.display({ headers = { "dept_no" }, rows = { { "d009" } }, row_count = 1 })
      local results_buf = vim.fn.bufnr("[abcql] Query Results")
      local win = vim.fn.bufwinid(results_buf)
      vim.api.nvim_set_current_win(win)
      local lines = results_lines()
      local row = vim.fn.match(lines, "d009") + 1
      vim.api.nvim_win_set_cursor(win, { row, lines[row]:find("d009", 1, true) - 1 })
      vim.fn.maparg("K", "n", false, true).callback()

      local popup = vim.api.nvim_get_current_win()
      assert.are_not.equal(win, popup)
      local config = vim.api.nvim_win_get_config(popup)
      assert.are.equal(" dept_no = d009 ", config.title[1][1])
      local footer = table.concat(vim.tbl_map(function(c)
        return c[1]
      end, config.footer))
      assert.are.equal(" gf open  y yank  q close ", footer)
      assert.are.equal(vim.fn.strdisplaywidth(footer), config.width)
      assert.are.equal(1, config.height)
      vim.api.nvim_win_close(popup, true)
    end)
  end)

  describe("tabs", function()
    local function results_win()
      return vim.fn.bufwinid(vim.fn.bufnr("[abcql] Query Results"))
    end

    it("switches the results window between Result and Output with o", function()
      UI.open()
      UI.display({ headers = { "a" }, rows = { { "1" } }, row_count = 1 }, nil, { query = "select 1" })
      local win = results_win()
      vim.api.nvim_set_current_win(win)
      assert.is_not_nil(vim.wo[win].winbar:find("%#AbcqlTabActive#Result", 1, true))

      vim.cmd("normal o")
      assert.are.equal("[abcql] Query Output", vim.fn.bufname(vim.api.nvim_win_get_buf(win)))
      assert.is_not_nil(vim.wo[win].winbar:find("%#AbcqlTabActive#Output", 1, true))

      vim.cmd("normal o")
      assert.are.equal("[abcql] Query Results", vim.fn.bufname(vim.api.nvim_win_get_buf(win)))
    end)

    it("sets the pane apart from the editor on both tabs, and when it is shown again", function()
      UI.open()
      local expected = require("abcql.ui.highlights").RESULTS_WINHIGHLIGHT
      local editor_win = vim.api.nvim_get_current_win()
      local win = results_win()
      assert.are.equal(expected, vim.wo[win].winhighlight)
      assert.are.equal("", vim.wo[editor_win].winhighlight)
      vim.api.nvim_set_current_win(win)
      vim.cmd("normal o")
      assert.are.equal(expected, vim.wo[win].winhighlight)
      vim.cmd("normal o")
      vim.api.nvim_set_current_win(editor_win)
      UI.toggle_results()
      UI.toggle_results()
      assert.are.equal(expected, vim.wo[results_win()].winhighlight)
    end)

    it("goes back to the Result tab when a new result arrives", function()
      UI.open()
      local win = results_win()
      vim.api.nvim_set_current_win(win)
      vim.cmd("normal o")
      UI.display({ headers = { "a" }, rows = { { "1" } }, row_count = 1 })
      assert.are.equal("[abcql] Query Results", vim.fn.bufname(vim.api.nvim_win_get_buf(win)))
    end)

    it("keeps the Output tab across hiding and showing the panel", function()
      UI.open()
      vim.api.nvim_set_current_win(results_win())
      vim.cmd("normal o")
      UI.toggle_results()
      UI.toggle_results()
      local win = vim.fn.bufwinid(vim.fn.bufnr("[abcql] Query Output"))
      assert.are_not.equal(-1, win)
    end)
  end)

  describe("sort and filter", function()
    local original_input

    local function results_win()
      return vim.fn.bufwinid(vim.fn.bufnr("[abcql] Query Results"))
    end

    --- Put the cursor on a column's cell (header line 1, data from line 3) and press keys
    local function press(keys, line, header)
      local win = results_win()
      vim.api.nvim_set_current_win(win)
      local col = assert(results_lines()[1]:find(header, 1, true)) - 1
      vim.api.nvim_win_set_cursor(win, { line, col })
      vim.cmd("normal " .. keys)
    end

    --- First cell (id) of each data row as rendered
    local function ids()
      local out = {}
      local lines = results_lines()
      for i = 3, #lines do
        table.insert(out, (lines[i]:match("^%s*%d+%s+(%S+)")))
      end
      return out
    end

    before_each(function()
      original_input = vim.ui.input
      UI.open()
      UI.display({
        headers = { "id", "name", "total" },
        rows = { { "1", "b", "10" }, { "2", "a", "9" }, { "3", "c", "NULL" } },
        row_count = 3,
      })
    end)

    after_each(function()
      vim.ui.input = original_input
    end)

    it("sorts by the column under the cursor, cycling asc → desc → off", function()
      press("s", 1, "total")
      assert.are.same({ "3", "2", "1" }, ids())
      assert.is_not_nil(results_lines()[1]:find("total ▲", 1, true))
      assert.are.equal("3 rows • ▲ total", summary())
      assert.is_not_nil(plain_winbar():find(" ▲ total ", 1, true))
      press("s", 1, "total")
      assert.are.same({ "1", "2", "3" }, ids())
      assert.is_not_nil(results_lines()[1]:find("total ▼", 1, true))
      press("s", 1, "total")
      assert.are.same({ "1", "2", "3" }, ids())
      assert.is_nil(results_lines()[1]:find("▼", 1, true))
    end)

    it("keeps the cursor on the sorted column", function()
      press("s", 4, "name")
      local cursor = vim.api.nvim_win_get_cursor(results_win())
      assert.are.equal(4, cursor[1])
      assert.are.equal(results_lines()[1]:find("name", 1, true) - 1, cursor[2])
    end)

    it("resolves cell keys through the sorted rows", function()
      vim.ui.select = function(items, _, on_choice)
        on_choice("tsv")
      end
      press("s", 1, "name")
      press("yc", 3, "name")
      assert.are.equal("name\na\n", vim.fn.getreg('"'))
      press("yr", 3, "id")
      assert.are.equal("id\tname\ttotal\n2\ta\t9\n", vim.fn.getreg('"'))
      press("yC", 3, "name")
      assert.are.equal("name\na\nb\nc\n", vim.fn.getreg('"'))
    end)

    it("keeps or drops rows equal to the cell under the cursor", function()
      press("=", 3, "name")
      assert.are.same({ "1" }, ids())
      assert.are.equal("1/3 • ≈ name = 'b'", summary())
      assert.is_not_nil(results_lines()[1]:find("≈ name", 1, true))
      press("F", 3, "name")
      press("!", 5, "total")
      assert.are.same({ "1", "2" }, ids())
      assert.are.equal("2/3 • ≈ total IS NOT NULL", summary())
    end)

    it("filters by text from a prompt and clears everything with X", function()
      vim.ui.input = function(_, on_confirm)
        on_confirm("name:A")
      end
      press("s", 1, "id")
      press("f", 3, "id")
      assert.are.same({ "2" }, ids())
      press("X", 3, "id")
      assert.are.same({ "1", "2", "3" }, ids())
      assert.are.equal("3 rows", summary())
    end)

    it("says under the table how many rows the filter hides, and how to undo it", function()
      press("=", 3, "name")
      local marks = virtual_lines()
      assert.are.equal(1, #marks)
      assert.are.equal(2, marks[1][1]) -- under the last row
      assert.are.same({ "", "    2 rows hidden by the filter · F drop the last · X clear all" }, marks[1][2])
      press("X", 3, "id")
      assert.are.same({}, virtual_lines())
    end)

    it("marks the filtered and the sorted column in the header and as winbar chips", function()
      press("s", 1, "total")
      press("!", 3, "total")
      press("=", 3, "name")
      assert.is_not_nil(results_lines()[1]:find("≈ name", 1, true))
      assert.is_not_nil(results_lines()[1]:find("≈ total ▲", 1, true))
      local plain = plain_winbar()
      local first = plain:find(" ≈ total IS NOT NULL ", 1, true)
      local second = plain:find(" ≈ name = 'a' ", 1, true)
      local sort = plain:find(" ▲ total ", 1, true)
      assert.is_true(first < second and second < sort)
      assert.is_not_nil(results_winbar():find("%#AbcqlChipFilterMark#≈", 1, true))
      assert.is_not_nil(results_winbar():find("%#AbcqlChipHeaderSorted#▲", 1, true))
    end)

    it("says when no row matches the filter", function()
      vim.ui.input = function(_, on_confirm)
        on_confirm("zzz")
      end
      press("f", 3, "id")
      assert.are.equal(" No rows match the filter", results_lines()[3])
      assert.are.equal("0/3 • ≈ ~ 'zzz'", summary())
    end)

    it("exposes the visible rows for export", function()
      press("s", 1, "total")
      press("!", 3, "total")
      local visible, filtered = UI.get_visible_results()
      assert.is_true(filtered)
      assert.are.same({ { "2", "a", "9" }, { "1", "b", "10" } }, visible.rows)
      assert.are.equal(3, #UI.get_current_results().rows)
    end)

    it("treats the text 'NULL' of a typed result as a value", function()
      UI.display({
        headers = { "id", "name", "total" },
        rows = { { "1", "NULL", "10" }, { "2", vim.NIL, "9" } },
        row_count = 2,
        typed_nulls = true,
      })
      press("=", 3, "name")
      assert.are.same({ "1" }, ids())
      assert.are.equal("1/2 • ≈ name = 'NULL'", summary())
      press("X", 3, "id")
      press("=", 4, "name")
      assert.are.same({ "2" }, ids())
      assert.are.equal("1/2 • ≈ name IS NULL", summary())
    end)

    it("reads the text 'NULL' of an untyped result (older history) as SQL NULL", function()
      local results = UI.get_current_results()
      assert.is_true(results.typed_nulls)
      assert.are.equal(vim.NIL, results.rows[3][3])
    end)

    it("follows the foreign key of the cell under the cursor with gf", function()
      local Follow = require("abcql.db.follow")
      local original_follow = Follow.follow
      local called
      Follow.follow = function(ds, database, sql, results, row_idx, col_idx)
        called = { ds = ds.name, database = database, sql = sql, row = results.rows[row_idx][col_idx] }
      end
      -- A history entry: only the datasource name and database are known
      UI.display({ headers = { "id", "customer_id" }, rows = { { "1", "42" }, { "2", "43" } }, row_count = 2 }, nil, {
        query = "SELECT * FROM orders",
        history_position = "history 1/1",
        datasource = { name = "dev", adapter = { config = { database = "shop" } } },
      })
      press("gf", 4, "customer_id")
      Follow.follow = original_follow
      assert.are.same({ ds = "dev", database = "shop", sql = "SELECT * FROM orders", row = "43" }, called)
    end)

    it("resets the view when a new result is displayed", function()
      press("=", 3, "name")
      UI.display({ headers = { "id" }, rows = { { "7" }, { "8" } }, row_count = 2 })
      assert.are.equal("2 rows", summary())
      local _, filtered = UI.get_visible_results()
      assert.is_false(filtered)
    end)
  end)

  describe("vertical view", function()
    local original_select_ui

    --- The results window, whichever of its tabs is shown
    local function results_win()
      local win = vim.fn.bufwinid(vim.fn.bufnr("[abcql] Query Results"))
      return win ~= -1 and win or vim.fn.bufwinid(vim.fn.bufnr("[abcql] Query Output"))
    end

    --- Press keys in the results window with the cursor on a line (and byte column)
    local function press(keys, line, col)
      local win = results_win()
      vim.api.nvim_set_current_win(win)
      if line then
        vim.api.nvim_win_set_cursor(win, { line, col or 0 })
      end
      -- Not :normal, which skips a leading <Tab>
      vim.api.nvim_feedkeys(keys, "mx", false)
    end

    local function cursor()
      return vim.api.nvim_win_get_cursor(results_win())
    end

    --- Text from the cursor to the end of its line
    local function under_cursor()
      local at = cursor()
      return results_lines()[at[1]]:sub(at[2] + 1)
    end

    --- The sticky line's text, nil when it is hidden
    local function sticky_text()
      vim.api.nvim_exec_autocmds("WinScrolled", { pattern = tostring(results_win()) })
      for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        if vim.api.nvim_win_get_config(win).relative ~= "" then
          return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, 1, false)[1]
        end
      end
      return nil
    end

    before_each(function()
      original_select_ui = vim.ui.select
      UI.open()
      UI.display({
        headers = { "id", "name", "total" },
        rows = { { "1", "b", "10" }, { "2", "a", "9" }, { "3", "c", vim.NIL } },
        row_count = 3,
        typed_nulls = true,
      })
    end)

    after_each(function()
      vim.ui.select = original_select_ui
    end)

    it("switches between the grid and one block per record with x", function()
      local grid = results_lines()
      assert.is_nil(plain_winbar():find("vertical", 1, true))
      press("x")
      assert.are.same({
        " 1 ",
        "      id  1",
        "    name  b",
        "   total  10",
        " 2 ",
        "      id  2",
        "    name  a",
        "   total  9",
        " 3 ",
        "      id  3",
        "    name  c",
        "   total  NULL",
      }, results_lines())
      assert.is_not_nil(plain_winbar():find("☰ vertical", 1, true))
      assert.are.equal("3 rows", summary())
      press("x")
      assert.are.same(grid, results_lines())
      assert.is_nil(plain_winbar():find("vertical", 1, true))
    end)

    it("keeps the cursor on the same record and column when switching", function()
      local name_col = results_lines()[1]:find("name", 1, true) - 1
      press("x", 4, name_col)
      assert.are.same({ 7, 10 }, cursor())
      assert.are.equal("a", under_cursor())
      press("x")
      assert.are.same({ 4, name_col }, cursor())
    end)

    it("starts on the record's first field when switched from the row-number gutter", function()
      press("x", 4, 0)
      assert.are.same({ 6, 10 }, cursor())
      assert.are.equal(5, vim.fn.line("w0", results_win()))
    end)

    it("wraps long values under the value column, and puts the options back", function()
      local win = results_win()
      local before = { vim.wo[win].breakindent, vim.wo[win].breakindentopt, vim.wo[win].linebreak }
      press("x")
      assert.is_true(vim.wo[win].wrap)
      assert.is_true(vim.wo[win].breakindent)
      assert.are.equal("column:10", vim.wo[win].breakindentopt)
      -- The Output tab wraps its own way
      press("o")
      assert.is_true(vim.wo[win].wrap)
      assert.are.same(before, { vim.wo[win].breakindent, vim.wo[win].breakindentopt, vim.wo[win].linebreak })
      press("o")
      assert.are.equal("column:10", vim.wo[win].breakindentopt)
      press("x")
      assert.is_false(vim.wo[win].wrap)
      assert.are.same(before, { vim.wo[win].breakindent, vim.wo[win].breakindentopt, vim.wo[win].linebreak })
    end)

    it("applies to the results that follow, until the UI is closed", function()
      press("x")
      UI.display({ headers = { "a" }, rows = { { "7" } }, row_count = 1 })
      assert.are.same({ " 1 ", "   a  7" }, results_lines())
      UI.toggle_results()
      UI.toggle_results()
      assert.are.same({ " 1 ", "   a  7" }, results_lines())
      assert.are.equal("column:6", vim.wo[results_win()].breakindentopt)
      UI.close()
      sql_buffer()
      UI.open()
      UI.display({ headers = { "a" }, rows = { { "7" } }, row_count = 1 })
      assert.are.equal(" 1  7 ", results_lines()[3])
    end)

    it("leaves errors and writes alone, but can be switched on from one", function()
      UI.display("boom")
      press("x")
      assert.is_not_nil(plain_winbar():find("☰ vertical", 1, true))
      assert.is_false(vim.wo[results_win()].wrap)
      assert.is_not_nil(table.concat(results_lines(), "\n"):find("boom", 1, true))
      UI.display({ headers = { "a" }, rows = { { "7" } }, row_count = 1 })
      assert.are.same({ " 1 ", "   a  7" }, results_lines())
    end)

    it("moves by field with <Tab>, past the record lines and around the ends", function()
      press("x")
      local tab = vim.keycode("<Tab>")
      local s_tab = vim.keycode("<S-Tab>")
      press(tab, 1)
      assert.are.same({ 2, 10 }, cursor())
      press(tab, 4)
      assert.are.same({ 6, 10 }, cursor())
      press(s_tab, 6)
      assert.are.same({ 4, 10 }, cursor())
      press(s_tab, 5)
      assert.are.same({ 4, 10 }, cursor())
      press(s_tab, 1)
      assert.are.same({ 12, 10 }, cursor())
      press(tab, 12)
      assert.are.same({ 2, 10 }, cursor())
    end)

    it("moves to the same field of the next and previous record with ]r and [r", function()
      press("x")
      press("]r", 3, 10)
      assert.are.same({ 7, 10 }, cursor())
      press("]r")
      press("]r")
      assert.are.same({ 11, 10 }, cursor())
      press("2[r")
      assert.are.same({ 3, 10 }, cursor())
      press("[r")
      assert.are.same({ 3, 10 }, cursor())
      press("]r", 5)
      assert.are.same({ 9, 0 }, cursor())
    end)

    it("moves by row with ]r and [r in the grid too", function()
      local name_col = results_lines()[1]:find("name", 1, true) - 1
      press("]r", 1, name_col)
      assert.are.same({ 3, name_col }, cursor())
      press("9]r")
      assert.are.same({ 5, name_col }, cursor())
      press("[r")
      assert.are.same({ 4, name_col }, cursor())
      press("[r", 1, name_col)
      assert.are.same({ 1, name_col }, cursor())
    end)

    it("sorts and filters by the field under the cursor, staying on it", function()
      press("x")
      press("s", 3) -- on the name, not the value
      assert.are.equal("3 rows • ▲ name", summary())
      assert.are.equal("   name ▲  a", results_lines()[3])
      assert.are.equal("a", under_cursor())
      press("X")
      press("=", 7)
      assert.are.equal("1/3 • ≈ name = 'a'", summary())
      assert.are.same({ " 1 ", "       id  2", "   ≈ name  a", "    total  9" }, results_lines())
      assert.are.equal("a", under_cursor())
      assert.are.same(
        { "", "    2 rows hidden by the filter · F drop the last · X clear all" },
        virtual_lines()[1][2]
      )
      press("=", 1) -- a record line has no field
      assert.are.equal("1/3 • ≈ name = 'a'", summary())
    end)

    it("says when no row matches the filter, and comes back from it", function()
      local original_input = vim.ui.input
      vim.ui.input = function(_, on_confirm)
        on_confirm("zzz")
      end
      press("x")
      press("f")
      vim.ui.input = original_input
      assert.are.same({ " No rows match the filter" }, results_lines())
      press("]r")
      press(vim.keycode("<Tab>"))
      press("F")
      assert.are.equal(12, #results_lines())
    end)

    it("yanks the field, the record (from its record line too) and the column", function()
      vim.ui.select = function(_, _, on_choice)
        on_choice("tsv")
      end
      press("x")
      press("yc", 7)
      assert.are.equal("name\na\n", vim.fn.getreg('"'))
      press("yr", 5)
      assert.are.equal("id\tname\ttotal\n2\ta\t9\n", vim.fn.getreg('"'))
      press("yC", 7)
      assert.are.equal("name\nb\na\nc\n", vim.fn.getreg('"'))
    end)

    it("pins the record line while its fields scroll, and keeps the cursor off it", function()
      local rows = {}
      for i = 1, 1200 do
        rows[i] = { tostring(i), "n" .. i, "t" }
      end
      UI.display({ headers = { "id", "name", "total" }, rows = rows, row_count = 1200 })
      press("x")
      assert.is_nil(sticky_text())
      local win = results_win()
      vim.api.nvim_win_call(win, function()
        vim.fn.winrestview({ topline = 4 * 6 + 3, lnum = 4 * 6 + 6 })
      end)
      local text = sticky_text()
      assert.are.equal(vim.api.nvim_win_get_width(win), vim.fn.strdisplaywidth(text))
      assert.is_not_nil(text:find("^    7 ─"))
      assert.is_not_nil(text:find("─ 7 of 1,200 $"))
      press("H")
      assert.are.equal(4 * 6 + 4, cursor()[1])
      -- Back to the grid: its own sticky header, over the same record
      press("x")
      assert.are.equal("1", results_lines()[3]:match("^%s*%d+%s+(%d+)"))
      assert.is_not_nil(results_lines()[cursor()[1]]:find(" n7 ", 1, true))
    end)

    it("follows the foreign key of the field under the cursor", function()
      local Follow = require("abcql.db.follow")
      local original_follow = Follow.follow
      local called
      Follow.follow = function(_, _, _, results, row_idx, col_idx)
        called = { results.headers[col_idx], results.rows[row_idx][col_idx] }
      end
      UI.display({ headers = { "id", "customer_id" }, rows = { { "1", "42" }, { "2", "43" } }, row_count = 2 }, nil, {
        query = "SELECT * FROM orders",
        history_position = "history 1/1",
        datasource = { name = "dev", adapter = { config = { database = "shop" } } },
      })
      press("x")
      press("gf", 6)
      Follow.follow = original_follow
      assert.are.same({ "customer_id", "43" }, called)
    end)
  end)

  describe("sticky grid header", function()
    it("never covers the cursor", function()
      UI.open()
      local rows = {}
      for i = 1, 100 do
        rows[i] = { tostring(i) }
      end
      UI.display({ headers = { "id" }, rows = rows, row_count = 100 })
      local win = vim.fn.bufwinid(vim.fn.bufnr("[abcql] Query Results"))
      vim.api.nvim_set_current_win(win)
      vim.cmd("normal! 50GztH")
      assert.is_true(vim.api.nvim_win_get_cursor(win)[1] > vim.fn.line("w0", win))
    end)
  end)

  describe("history navigation", function()
    local original_stdpath, data_dir, History

    before_each(function()
      data_dir = vim.fn.tempname()
      original_stdpath = vim.fn.stdpath
      vim.fn.stdpath = function(what)
        return what == "data" and data_dir or original_stdpath(what)
      end
      package.loaded["abcql.history"] = nil
      package.loaded["abcql.history.storage"] = nil
      History = require("abcql.history")
      UI.open()
    end)

    after_each(function()
      History.flush()
      vim.fn.stdpath = original_stdpath
      vim.fn.delete(data_dir, "rf")
      package.loaded["abcql.history"] = nil
      package.loaded["abcql.history.storage"] = nil
    end)

    --- Save a query like Query.run does and show it as the live result
    local function run(sql, results, err)
      local _, id = History.save(sql, "dev", "shop", results, err)
      UI.display(err or results, nil, { query = sql, history_id = id })
    end

    local function first_cell()
      return results_lines()[3]:match("^%s*%d+%s+(%S+)")
    end

    it("shows the previous query on the first step back", function()
      run("SELECT 1", { headers = { "n" }, rows = { { "1" } }, row_count = 1 })
      run("SELECT 2", { headers = { "n" }, rows = { { "2" } }, row_count = 1 })
      UI.history_back()
      assert.are.equal("1", first_cell())
      assert.is_not_nil(
        vim.wo[vim.fn.bufwinid(vim.fn.bufnr("[abcql] Query Results"))].winbar:find("history 1/1", 1, true)
      )
      UI.history_forward()
      assert.are.equal("2", first_cell())
    end)

    it("comes back to a live error, not the last table shown", function()
      run("SELECT 1", { headers = { "n" }, rows = { { "1" } }, row_count = 1 })
      run("SELECT nope", nil, "Unknown column 'nope'")
      UI.history_back()
      assert.are.equal("1", first_cell())
      UI.history_forward()
      assert.is_not_nil(table.concat(results_lines(), "\n"):find("Unknown column 'nope'", 1, true))
    end)
  end)

  describe("keys legend", function()
    it("lists every results key in a float that g? closes again", function()
      UI.open()
      local results_buf = vim.fn.bufnr("[abcql] Query Results")
      local results_win = vim.fn.bufwinid(results_buf)
      vim.api.nvim_set_current_win(results_win)

      vim.cmd("normal g?")
      local win = vim.api.nvim_get_current_win()
      assert.are_not.equal(results_win, win)
      local text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):lower()
      vim.cmd("normal g?")
      local still_open = vim.api.nvim_win_is_valid(win)
      pcall(vim.api.nvim_win_close, win, true)

      local missing = {}
      for _, map in ipairs(vim.api.nvim_buf_get_keymap(results_buf, "n")) do
        if map.lhs ~= "g?" and not text:find(map.lhs:lower(), 1, true) then
          table.insert(missing, map.lhs)
        end
      end
      assert.are.same({}, missing)
      assert.is_false(still_open)
      assert.are.equal(results_win, vim.api.nvim_get_current_win())
    end)
  end)

  describe("tree keys legend", function()
    it("lists every tree key in a float that g? closes again", function()
      UI.open()
      UI.toggle_tree()
      local tree_buf = vim.fn.bufnr("[abcql] Data Sources")
      local tree_win = vim.fn.bufwinid(tree_buf)
      vim.api.nvim_set_current_win(tree_win)

      vim.cmd("normal g?")
      local win = vim.api.nvim_get_current_win()
      assert.are_not.equal(tree_win, win)
      local text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):lower()
      vim.cmd("normal g?")
      local still_open = vim.api.nvim_win_is_valid(win)
      pcall(vim.api.nvim_win_close, win, true)

      local missing = {}
      for _, map in ipairs(vim.api.nvim_buf_get_keymap(tree_buf, "n")) do
        local lhs = map.lhs:gsub("^" .. vim.pesc(vim.g.mapleader or "\\"), "<leader>")
        if lhs ~= "g?" and not text:find(lhs:lower(), 1, true) then
          table.insert(missing, map.lhs)
        end
      end
      assert.are.same({}, missing)
      assert.is_false(still_open)
      assert.are.equal(tree_win, vim.api.nvim_get_current_win())
    end)
  end)

  describe("tree navigation", function()
    it("sizes the tree as a fraction of the screen, or in columns", function()
      vim.o.columns = 200
      UI.open()
      UI.toggle_tree()
      local function width()
        return vim.api.nvim_win_get_width(vim.fn.bufwinid(vim.fn.bufnr("[abcql] Data Sources")))
      end
      assert.are.equal(60, width()) -- default 0.3
      UI.toggle_tree()
      require("abcql.config").ui.tree_width = 45
      UI.toggle_tree()
      assert.are.equal(45, width())
      vim.o.columns = 80
    end)

    it("expands with l and collapses or climbs with h", function()
      UI.open()
      UI.toggle_tree()
      local ds_node = require("abcql.ui.tree").get_root().children[1]
      local column = { type = "column", name = "id", level = 2, expanded = false, metadata = {} }
      local orders =
        { type = "table", name = "orders", level = 1, expanded = false, children = { column }, metadata = {} }
      ds_node.expanded = false
      ds_node.children = { orders }
      UI.refresh_tree()
      local tree_win = vim.fn.bufwinid(vim.fn.bufnr("[abcql] Data Sources"))
      vim.api.nvim_set_current_win(tree_win)
      vim.api.nvim_win_set_cursor(tree_win, { 1, 0 })
      local function line()
        return vim.api.nvim_win_get_cursor(tree_win)[1]
      end

      vim.cmd("normal l")
      assert.is_true(ds_node.expanded)
      assert.are.equal(1, line())
      vim.cmd("normal l")
      assert.are.equal(2, line())
      vim.cmd("normal l")
      assert.is_true(orders.expanded)
      vim.cmd("normal l")
      assert.are.equal(3, line())
      vim.cmd("normal l")
      assert.are.equal(3, line())

      vim.cmd("normal h")
      assert.are.equal(2, line())
      vim.cmd("normal h")
      assert.is_false(orders.expanded)
      assert.are.equal(2, line())
      vim.cmd("normal h")
      assert.are.equal(1, line())
      vim.cmd("normal h")
      assert.is_false(ds_node.expanded)
      assert.has_no.errors(function()
        vim.cmd("normal h")
      end)
    end)
  end)

  describe("tree browse key", function()
    it("browses the table under the cursor with b", function()
      UI.open()
      UI.toggle_tree()
      local Tree = require("abcql.ui.tree")
      local original_browse = Tree.browse_table_data
      local browsed
      Tree.browse_table_data = function(node)
        browsed = node
      end
      local ds_node = Tree.get_root().children[1]
      local orders = { type = "table", name = "orders", level = 1, metadata = {} }
      ds_node.expanded = true
      ds_node.children = { orders }
      UI.refresh_tree()
      local tree_win = vim.fn.bufwinid(vim.fn.bufnr("[abcql] Data Sources"))
      vim.api.nvim_set_current_win(tree_win)
      vim.api.nvim_win_set_cursor(tree_win, { 2, 0 })
      vim.cmd("normal b")
      Tree.browse_table_data = original_browse
      assert.are.equal(orders, browsed)
    end)
  end)

  describe("tree structure float", function()
    it("shows the structure of the table under the cursor on K", function()
      local Backend = require("abcql.backend")
      local original_call = Backend.call
      Backend.call = function(_, request, callback)
        local answers = {
          columns = { { name = "id", type = "int" } },
          constraints = { primary_key = { "id" }, foreign_keys = {} },
          indexes = {},
        }
        callback({ result = answers[request.op] }, nil)
      end

      UI.open()
      UI.toggle_tree()
      local Tree = require("abcql.ui.tree")
      local ds_node = Tree.get_root().children[1]
      ds_node.expanded = true
      ds_node.children = {
        {
          type = "table",
          name = "orders",
          level = 1,
          expanded = false,
          metadata = { datasource = ds_node.metadata.datasource, database_name = "shop", table_name = "orders" },
        },
      }
      UI.refresh_tree()
      local tree_win = vim.fn.bufwinid(vim.fn.bufnr("[abcql] Data Sources"))
      vim.api.nvim_set_current_win(tree_win)
      vim.api.nvim_win_set_cursor(tree_win, { 2, 0 })

      vim.cmd("normal K")
      Backend.call = original_call

      local float_text
      for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        if vim.api.nvim_win_get_config(win).relative ~= "" then
          float_text = table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false), "\n")
          vim.api.nvim_win_close(win, true)
        end
      end
      assert.is_not_nil(float_text)
      assert.is_not_nil(float_text:find("shop.orders", 1, true))
      assert.is_not_nil(float_text:find("PK", 1, true))
    end)
  end)

  describe("running indicator", function()
    it("sets and clears the running winbar", function()
      UI.open()
      local ds = require("abcql.db").connectionRegistry:get_datasource("dev")
      UI.set_running("select sleep(1)", ds)
      local results_win = vim.fn.bufwinid(vim.fn.bufnr("[abcql] Query Results"))
      assert.is_not_nil(vim.wo[results_win].winbar:find("running", 1, true))
      assert.is_not_nil(vim.wo[results_win].winbar:find("g? keys", 1, true))
      assert.has_no.errors(UI.clear_running)
    end)

    it("dims the previous result and says what it is", function()
      local columns = vim.o.columns
      vim.o.columns = 200
      UI.open()
      UI.display({ headers = { "a" }, rows = { { "1" }, { "2" } }, row_count = 2 })
      local ds = require("abcql.db").connectionRegistry:get_datasource("dev")
      UI.set_running("select sleep(1)", ds)
      assert.is_not_nil(plain_winbar():find("⟳ running ", 1, true))
      assert.is_not_nil(plain_winbar():find("previous result · 2 rows · just now · <C-c> cancel", 1, true))
      local buf = vim.fn.bufnr("[abcql] Query Results")
      local stale = vim.api.nvim_create_namespace("abcql_results_stale")
      local marks = vim.api.nvim_buf_get_extmarks(buf, stale, 0, -1, { details = true })
      assert.are.equal(1, #marks)
      assert.are.equal("AbcqlStale", marks[1][4].hl_group)

      UI.display({ headers = { "a" }, rows = { { "3" } }, row_count = 1 })
      assert.are.same({}, vim.api.nvim_buf_get_extmarks(buf, stale, 0, -1, {}))
      vim.o.columns = columns
    end)
  end)

  describe("toggle_tree", function()
    it("opens and closes the tree window", function()
      UI.open()
      UI.toggle_tree()
      assert.is_true(UI.tree_visible())
      local tree_buf = vim.fn.bufnr("[abcql] Data Sources")
      local lines = vim.api.nvim_buf_get_lines(tree_buf, 0, -1, false)
      -- the winbar names the panel, so the first line is already a datasource
      assert.is_not_nil(lines[1]:find("dev", 1, true))
      local tree_win = vim.fn.bufwinid(tree_buf)
      assert.is_not_nil(vim.wo[tree_win].winbar:find("data sources", 1, true))
      assert.is_not_nil(vim.wo[tree_win].winbar:find("g? keys", 1, true))
      UI.toggle_tree()
      assert.is_false(UI.tree_visible())
      assert.has_no.errors(UI.toggle_tree)
      assert.is_true(UI.tree_visible())
    end)
  end)

  describe("active database in the tree", function()
    it("marks the datasource's database, then the one a session moved to", function()
      require("abcql.config").ui.icons = false
      UI.open()
      local Database = require("abcql.db")
      local editor_buf = UI.get_editor_buf()
      Database.buffer_datasources[editor_buf] = Database.connectionRegistry:get_datasource("dev")
      UI.toggle_tree()
      local root = require("abcql.ui.tree").get_root()
      local dev = root.children[1]
      dev.expanded = true
      dev.children = {
        { type = "database", name = "shop", level = 1, metadata = { datasource_name = "dev" } },
        { type = "database", name = "sys", level = 1, metadata = { datasource_name = "dev" } },
      }
      UI.refresh_tree()
      local function tree_lines()
        return vim.api.nvim_buf_get_lines(vim.fn.bufnr("[abcql] Data Sources"), 0, -1, false)
      end
      assert.is_not_nil(tree_lines()[2]:find("shop%s+●$"))
      assert.is_nil(tree_lines()[3]:find("●", 1, true))

      local Sessions = require("abcql.db.session")
      local original_state = Sessions.state
      Sessions.state = function()
        return { database = "sys" }
      end
      vim.api.nvim_exec_autocmds("User", { pattern = "AbcqlSessionChanged", modeline = false })
      local lines = tree_lines()
      Sessions.state = original_state
      Database.buffer_datasources[editor_buf] = nil
      assert.is_nil(lines[2]:find("●", 1, true))
      assert.is_not_nil(lines[3]:find("sys%s+●$"))
    end)

    it("follows the buffer shown in the editor window", function()
      require("abcql.config").setup({
        datasources = { dev = "mysql://u:p@localhost:3306/shop", prod = "mysql://u:p@localhost:3306/shop" },
      })
      require("abcql.config").ui.icons = false
      local Database = require("abcql.db")
      local first = vim.api.nvim_get_current_buf()
      Database.buffer_datasources[first] = Database.connectionRegistry:get_datasource("dev")
      UI.open()
      UI.toggle_tree()
      local function marked()
        local out = {}
        for _, line in ipairs(vim.api.nvim_buf_get_lines(vim.fn.bufnr("[abcql] Data Sources"), 0, -1, false)) do
          local name = line:match("^%S+ %* (%S+)")
          if name then
            table.insert(out, name)
          end
        end
        return out
      end
      assert.are.same({ "dev" }, marked())

      vim.api.nvim_set_current_win(vim.fn.bufwinid(first))
      local second = sql_buffer()
      Database.buffer_datasources[second] = Database.connectionRegistry:get_datasource("prod")
      vim.api.nvim_exec_autocmds("User", { pattern = "AbcqlDatasourceAttached", modeline = false })
      local after_switch = marked()
      local editor_after_switch = UI.get_editor_buf()

      vim.api.nvim_set_current_buf(first)
      local after_return = marked()
      Database.buffer_datasources[first] = nil
      Database.buffer_datasources[second] = nil
      assert.are.equal(second, editor_after_switch)
      assert.are.same({ "prod" }, after_switch)
      assert.are.same({ "dev" }, after_return)
    end)
  end)

  describe("close", function()
    it("keeps a pre-existing editor buffer and removes the panels", function()
      local buf = sql_buffer()
      UI.open()
      UI.close()
      assert.is_true(vim.api.nvim_buf_is_valid(buf))
      assert.are.equal(-1, vim.fn.bufnr("[abcql] Query Results"))
      assert.is_false(UI.is_valid())
    end)
  end)
end)
