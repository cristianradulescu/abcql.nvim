describe("History", function()
  local History
  local original_stdpath
  local original_notify
  local test_dir

  before_each(function()
    -- Create a temporary test directory
    test_dir = vim.fn.tempname()
    vim.fn.mkdir(test_dir, "p")

    -- Mock stdpath to return our test directory
    original_stdpath = vim.fn.stdpath
    vim.fn.stdpath = function(what)
      if what == "data" then
        return test_dir
      end
      return original_stdpath(what)
    end

    -- Mock vim.notify to avoid test output noise
    original_notify = vim.notify
    vim.notify = function() end

    -- Clear module caches to get fresh state
    package.loaded["abcql.history"] = nil
    package.loaded["abcql.history.init"] = nil
    package.loaded["abcql.history.storage"] = nil

    -- Load fresh instance
    History = require("abcql.history")
  end)

  after_each(function()
    -- Let pending history writes land before their directory goes away
    History.flush()

    -- Restore mocks
    vim.fn.stdpath = original_stdpath
    vim.notify = original_notify

    -- Clean up test directory
    vim.fn.delete(test_dir, "rf")
  end)

  describe("save", function()
    it("should save a successful query to history", function()
      local result = {
        headers = { "id", "name" },
        rows = { { "1", "Alice" }, { "2", "Bob" } },
      }

      local ok = History.save("SELECT * FROM users", "test_ds", "testdb", result, nil)

      assert.is_true(ok)
      assert.equals(1, History.count())
    end)

    it("should save a failed query to history", function()
      local ok = History.save("SELECT * FROM invalid", "test_ds", "testdb", nil, "Table not found")

      assert.is_true(ok)
      assert.equals(1, History.count())
    end)

    it("should reset position to latest after saving", function()
      local result = { headers = { "id" }, rows = { { "1" } } }

      -- Save first entry
      History.save("SELECT 1", "test_ds", "testdb", result, nil)

      -- Navigate back
      History.go_back()
      assert.is_false(History.is_at_latest())

      -- Save new entry should reset to latest
      History.save("SELECT 2", "test_ds", "testdb", result, nil)
      assert.is_true(History.is_at_latest())
    end)

    it("should handle nil database", function()
      local result = { headers = { "id" }, rows = { { "1" } } }

      local ok = History.save("SHOW DATABASES", "test_ds", nil, result, nil)

      assert.is_true(ok)
      assert.equals(1, History.count())
    end)
  end)

  describe("history_rows", function()
    local result
    local original_db

    before_each(function()
      result = {
        headers = { "id", "email" },
        rows = { { "1", "a@example.com" }, { "2", "b@example.com" } },
        row_count = 2,
        duration_ms = 4,
      }
      original_db = package.loaded["abcql.db"]
    end)

    after_each(function()
      package.loaded["abcql.db"] = original_db
      package.loaded["abcql.config"] = nil
    end)

    local function with_datasource(flag)
      package.loaded["abcql.db"] = {
        connectionRegistry = {
          get_datasource = function(_, name)
            return name == "prod" and { name = "prod", history_rows = flag } or nil
          end,
        },
      }
    end

    local function stored(id)
      return History.get_entry(id).result
    end

    it("keeps rows by default", function()
      local _, id = History.save("SELECT * FROM users", "dev", "app", result, nil)
      assert.are.equal(2, #stored(id).rows)
      assert.is_nil(stored(id).rows_omitted)
    end)

    it("keeps the query and outcome but not the rows for a datasource with history_rows = false", function()
      with_datasource(false)
      local _, id = History.save("SELECT * FROM users", "prod", "app", result, nil)
      local entry = History.get_entry(id)
      assert.are.equal("SELECT * FROM users", entry.query)
      assert.are.same({}, entry.result.rows)
      assert.is_true(entry.result.rows_omitted)
      assert.are.same({ "id", "email" }, entry.result.headers)
      assert.are.equal(2, entry.result.row_count)
      assert.are.equal(4, entry.result.duration_ms)
      -- nothing of the rows reached the file
      assert.is_true(History.flush())
      local f = assert(io.open(require("abcql.history.storage").get_entry_path(id)))
      assert.is_nil(f:read("*a"):find("example.com", 1, true))
      f:close()
      -- the live result shown on screen is untouched
      assert.are.equal(2, #result.rows)
    end)

    it("follows query.history_rows unless the datasource overrides it", function()
      -- a stub: the real setup() would read the user's datasource files
      package.loaded["abcql.config"] = { query = { history_rows = false } }
      with_datasource(nil)
      local _, id = History.save("SELECT 1", "dev", "app", result, nil)
      assert.is_true(stored(id).rows_omitted)

      with_datasource(true)
      _, id = History.save("SELECT 1", "prod", "app", result, nil)
      assert.are.equal(2, #stored(id).rows)
    end)

    it("still saves errors", function()
      with_datasource(false)
      local _, id = History.save("SELECT * FROM nope", "prod", "app", nil, "Table 'nope' doesn't exist")
      assert.are.equal("Table 'nope' doesn't exist", History.get_entry(id).error)
    end)
  end)

  describe("count", function()
    it("should return 0 for empty history", function()
      assert.equals(0, History.count())
    end)

    it("should return correct count after multiple saves", function()
      local result = { headers = { "id" }, rows = { { "1" } } }

      History.save("SELECT 1", "test_ds", "testdb", result, nil)
      History.save("SELECT 2", "test_ds", "testdb", result, nil)
      History.save("SELECT 3", "test_ds", "testdb", result, nil)

      assert.equals(3, History.count())
    end)
  end)

  describe("is_at_latest", function()
    it("should return true when at position 0", function()
      assert.is_true(History.is_at_latest())
    end)

    it("should return false after navigating back", function()
      local result = { headers = { "id" }, rows = { { "1" } } }
      History.save("SELECT 1", "test_ds", "testdb", result, nil)

      History.go_back()

      assert.is_false(History.is_at_latest())
    end)
  end)

  describe("get_position", function()
    it("should return position and total count", function()
      local result = { headers = { "id" }, rows = { { "1" } } }
      History.save("SELECT 1", "test_ds", "testdb", result, nil)
      History.save("SELECT 2", "test_ds", "testdb", result, nil)

      local pos, total = History.get_position()

      assert.equals(0, pos)
      assert.equals(2, total)
    end)

    it("should update position after navigation", function()
      local result = { headers = { "id" }, rows = { { "1" } } }
      History.save("SELECT 1", "test_ds", "testdb", result, nil)
      History.save("SELECT 2", "test_ds", "testdb", result, nil)

      History.go_back()
      local pos, total = History.get_position()

      assert.equals(1, pos)
      assert.equals(2, total)
    end)
  end)

  describe("go_back", function()
    it("should return nil when history is empty", function()
      local entry = History.go_back()

      assert.is_nil(entry)
    end)

    it("should return the most recent entry on first go_back", function()
      local result = { headers = { "id" }, rows = { { "1" } } }
      History.save("SELECT * FROM users", "test_ds", "testdb", result, nil)

      local entry = History.go_back()

      assert.is_not_nil(entry)
      assert.equals("SELECT * FROM users", entry.query)
      assert.equals("test_ds", entry.datasource)
      assert.equals("testdb", entry.database)
    end)

    it("should navigate through multiple entries", function()
      local result = { headers = { "id" }, rows = { { "1" } } }
      History.save("SELECT 1", "test_ds", "testdb", result, nil)
      History.save("SELECT 2", "test_ds", "testdb", result, nil)
      History.save("SELECT 3", "test_ds", "testdb", result, nil)

      -- Collect all entries by navigating back
      local queries = {}
      for _ = 1, 3 do
        local entry = History.go_back()
        table.insert(queries, entry.query)
      end

      -- All three queries should be present (order may vary within same second)
      table.sort(queries)
      assert.equals("SELECT 1", queries[1])
      assert.equals("SELECT 2", queries[2])
      assert.equals("SELECT 3", queries[3])
    end)

    it("should return nil when at end of history", function()
      local result = { headers = { "id" }, rows = { { "1" } } }
      History.save("SELECT 1", "test_ds", "testdb", result, nil)

      History.go_back()
      local entry = History.go_back()

      assert.is_nil(entry)
    end)
  end)

  describe("set_live", function()
    local result = { headers = { "id" }, rows = { { "1" } } }

    it("skips the live result's own entry when going back", function()
      History.save("SELECT 1", "test_ds", "testdb", result, nil)
      local _, id = History.save("SELECT 2", "test_ds", "testdb", result, nil)
      History.set_live(id)

      assert.equals("SELECT 1", History.go_back().query)
      assert.are.same({ 1, 1 }, { History.get_position() })
      assert.is_nil(History.go_back())

      local entry, is_latest = History.go_forward()
      assert.is_nil(entry)
      assert.is_true(is_latest)
    end)

    it("walks forward over the older entries without showing the live one twice", function()
      History.save("SELECT 1", "test_ds", "testdb", result, nil)
      History.save("SELECT 2", "test_ds", "testdb", result, nil)
      local _, id = History.save("SELECT 3", "test_ds", "testdb", result, nil)
      History.set_live(id)

      History.go_back()
      assert.equals("SELECT 1", History.go_back().query)
      assert.equals("SELECT 2", History.go_forward().query)
      local _, is_latest = History.go_forward()
      assert.is_true(is_latest)
    end)

    it("keeps the newest entry reachable when the live result wasn't saved", function()
      History.save("SELECT 1", "test_ds", "testdb", result, nil)
      History.set_live(nil)
      assert.equals("SELECT 1", History.go_back().query)
    end)

    it("skips the live result's entry when it isn't the newest (a batch shows one of its statements)", function()
      History.save("SELECT 1", "test_ds", "testdb", result, nil)
      local _, id = History.save("SELECT 2", "test_ds", "testdb", result, nil)
      History.save("COMMIT", "test_ds", "testdb", result, nil)
      History.set_live(id)

      assert.equals("COMMIT", History.go_back().query)
      assert.equals("SELECT 1", History.go_back().query)
      assert.is_nil(History.go_back())
      assert.are.same({ 2, 2 }, { History.get_position() })
    end)

    it("goes back to the live position", function()
      History.save("SELECT 1", "test_ds", "testdb", result, nil)
      History.save("SELECT 2", "test_ds", "testdb", result, nil)
      History.go_back()
      History.set_live(nil)
      assert.is_true(History.is_at_latest())
    end)
  end)

  describe("go_to", function()
    local result = { headers = { "id" }, rows = { { "1" } } }

    it("loads an entry by id and continues navigation from it", function()
      local _, first = History.save("SELECT 1", "test_ds", "testdb", result, nil)
      History.save("SELECT 2", "test_ds", "testdb", result, nil)
      local _, live = History.save("SELECT 3", "test_ds", "testdb", result, nil)
      History.set_live(live)

      local entry, is_latest = History.go_to(first)
      assert.equals("SELECT 1", entry.query)
      assert.is_false(is_latest)
      assert.are.same({ 2, 2 }, { History.get_position() })
      assert.equals("SELECT 2", History.go_forward().query)
    end)

    it("says so for the live result, and returns nothing for an unknown id", function()
      local _, live = History.save("SELECT 1", "test_ds", "testdb", result, nil)
      History.set_live(live)
      local entry, is_latest = History.go_to(live)
      assert.is_nil(entry)
      assert.is_true(is_latest)
      entry, is_latest = History.go_to("19990101_000000_000000")
      assert.is_nil(entry)
      assert.is_false(is_latest)
    end)
  end)

  describe("go_forward", function()
    it("should return nil and is_latest=true when already at latest", function()
      local entry, is_latest = History.go_forward()

      assert.is_nil(entry)
      assert.is_true(is_latest)
    end)

    it("should return to latest result", function()
      local result = { headers = { "id" }, rows = { { "1" } } }
      History.save("SELECT 1", "test_ds", "testdb", result, nil)
      History.save("SELECT 2", "test_ds", "testdb", result, nil)

      History.go_back()
      assert.is_false(History.is_at_latest())

      local entry, is_latest = History.go_forward()
      assert.is_nil(entry)
      assert.is_true(is_latest)
      assert.is_true(History.is_at_latest())
    end)

    it("should navigate forward through entries", function()
      local result = { headers = { "id" }, rows = { { "1" } } }
      History.save("SELECT 1", "test_ds", "testdb", result, nil)
      History.save("SELECT 2", "test_ds", "testdb", result, nil)
      History.save("SELECT 3", "test_ds", "testdb", result, nil)

      -- Go back to oldest (3 steps)
      History.go_back()
      History.go_back()
      History.go_back()

      -- Collect queries going forward
      local queries = {}
      for _ = 1, 2 do
        local entry, is_latest = History.go_forward()
        assert.is_not_nil(entry)
        assert.is_false(is_latest)
        table.insert(queries, entry.query)
      end

      -- One more forward should return to latest
      local entry3, is_latest3 = History.go_forward()
      assert.is_nil(entry3)
      assert.is_true(is_latest3)

      -- Verify we got 2 entries while navigating forward
      assert.equals(2, #queries)
    end)
  end)

  describe("current", function()
    it("should return nil when at latest", function()
      assert.is_nil(History.current())
    end)

    it("should return current entry when viewing history", function()
      local result = { headers = { "id" }, rows = { { "1" } } }
      History.save("SELECT * FROM users", "test_ds", "testdb", result, nil)

      History.go_back()

      local current = History.current()
      assert.is_not_nil(current)
      assert.equals("SELECT * FROM users", current.query)
    end)
  end)

  describe("reset_to_latest", function()
    it("should reset position to 0", function()
      local result = { headers = { "id" }, rows = { { "1" } } }
      History.save("SELECT 1", "test_ds", "testdb", result, nil)
      History.go_back()

      assert.is_false(History.is_at_latest())

      History.reset_to_latest()

      assert.is_true(History.is_at_latest())
      assert.is_nil(History.current())
    end)
  end)

  describe("clear", function()
    it("should delete all history entries", function()
      local result = { headers = { "id" }, rows = { { "1" } } }
      History.save("SELECT 1", "test_ds", "testdb", result, nil)
      History.save("SELECT 2", "test_ds", "testdb", result, nil)
      History.save("SELECT 3", "test_ds", "testdb", result, nil)

      assert.equals(3, History.count())

      local deleted = History.clear()

      assert.equals(3, deleted)
      assert.equals(0, History.count())
    end)

    it("should reset navigation state", function()
      local result = { headers = { "id" }, rows = { { "1" } } }
      History.save("SELECT 1", "test_ds", "testdb", result, nil)
      History.go_back()

      History.clear()

      assert.is_true(History.is_at_latest())
      assert.is_nil(History.current())
    end)
  end)

  describe("get_recent", function()
    it("should return empty array for empty history", function()
      local entries = History.get_recent()

      assert.equals(0, #entries)
    end)

    it("should return recent entries with previews", function()
      local result = { headers = { "id" }, rows = { { "1" } } }
      History.save("SELECT * FROM users WHERE id = 1", "test_ds", "testdb", result, nil)
      History.save("SELECT * FROM orders", "test_ds", "testdb", nil, "Table not found")

      local entries = History.get_recent()

      assert.equals(2, #entries)
      -- Check that one succeeded and one failed
      local success_count = 0
      local fail_count = 0
      for _, e in ipairs(entries) do
        if e.success then
          success_count = success_count + 1
        else
          fail_count = fail_count + 1
        end
      end
      assert.equals(1, success_count)
      assert.equals(1, fail_count)
    end)

    it("should truncate long query previews", function()
      local result = { headers = { "id" }, rows = { { "1" } } }
      local long_query = "SELECT " .. string.rep("column, ", 20) .. "final_column FROM some_very_long_table_name"
      History.save(long_query, "test_ds", "testdb", result, nil)

      local entries = History.get_recent()

      assert.equals(1, #entries)
      assert.is_true(#entries[1].query_preview <= 53) -- 50 chars + "..."
      assert.is_true(entries[1].query_preview:match("%.%.%.$") ~= nil)
    end)

    it("should respect limit parameter", function()
      local result = { headers = { "id" }, rows = { { "1" } } }
      for i = 1, 10 do
        History.save("SELECT " .. i, "test_ds", "testdb", result, nil)
      end

      local entries = History.get_recent(3)

      assert.equals(3, #entries)
    end)

    it("should replace newlines with spaces in preview", function()
      local result = { headers = { "id" }, rows = { { "1" } } }
      local multiline_query = "SELECT *\nFROM users\nWHERE id = 1"
      History.save(multiline_query, "test_ds", "testdb", result, nil)

      local entries = History.get_recent()

      assert.equals(1, #entries)
      assert.is_nil(entries[1].query_preview:match("\n"))
    end)
  end)
end)

describe("History picker helpers", function()
  local History
  local original_stdpath
  local original_notify
  local test_dir

  before_each(function()
    test_dir = vim.fn.tempname()
    vim.fn.mkdir(test_dir, "p")
    original_stdpath = vim.fn.stdpath
    vim.fn.stdpath = function(what)
      if what == "data" then
        return test_dir
      end
      return original_stdpath(what)
    end
    original_notify = vim.notify
    vim.notify = function() end
    package.loaded["abcql.history"] = nil
    package.loaded["abcql.history.storage"] = nil
    History = require("abcql.history")
  end)

  after_each(function()
    History.flush()
    vim.fn.stdpath = original_stdpath
    vim.notify = original_notify
    vim.fn.delete(test_dir, "rf")
  end)

  it("get_entry loads a saved entry by id", function()
    History.save("select 1", "dev", "db", { headers = { "1" }, rows = { { "1" } } }, nil)
    local recent = History.get_recent(1)
    local entry = History.get_entry(recent[1].id)
    assert.are.equal("select 1", entry.query)
    assert.are.equal("dev", entry.datasource)
  end)

  it("insert_into_editor writes the query below the cursor with a semicolon", function()
    local buf = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_set_current_buf(buf)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "select 0;", "select 9;" })
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    History.insert_into_editor({ query = "select 1\nfrom t" })
    assert.are.same({ "select 0;", "select 1", "from t;", "select 9;" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  it("pick offers the actions for the chosen entry", function()
    History.save("select 1", "dev", "db", { headers = { "1" }, rows = { { "1" } } }, nil)
    local prompts = {}
    local original_select = vim.ui.select
    vim.ui.select = function(items, opts, on_choice)
      table.insert(prompts, opts.prompt)
      if #prompts == 1 then
        on_choice(items[1])
      else
        assert.are.same({ "Re-run", "Insert into editor", "Show stored result" }, items)
        on_choice(nil)
      end
    end
    History.pick()
    vim.ui.select = original_select
    assert.are.equal(2, #prompts)
    assert.are.equal("Query history:", prompts[1])
  end)

  it("get_recent lists entries without reading their rows", function()
    local query = "SELECT emp_no,\n       first_name\nFROM   employees\nLIMIT 50000"
    local rows = {}
    for i = 1, 1500 do
      rows[i] = { tostring(i), "x" }
    end
    History.save(query, "dev", "employees", { headers = { "a", "b" }, rows = rows, row_count = 1500 }, nil)
    History.flush()
    local id = History.get_recent(1)[1].id
    os.remove(require("abcql.history.storage").get_rows_path(id))

    local entry = History.get_recent(1)[1]
    assert.are.equal(query, entry.query)
    assert.are.equal("SELECT emp_no, first_name FROM employees LIMIT 500...", entry.query_preview)
    assert.are.equal("employees", entry.database)
    assert.are.equal(1500, entry.result.row_count)
    assert.is_nil(entry.result.rows)
    assert.is_true(entry.success)
  end)

  describe("preview_lines", function()
    it("shows where, when and the outcome as SQL comments, then the whole query", function()
      local lines = History.preview_lines({
        query = "SELECT *\nFROM employees\nLIMIT 50000",
        datasource = "dev",
        database = "employees",
        timestamp = os.time({ year = 2026, month = 12, day = 2, hour = 14, min = 29, sec = 31 }),
        result = { row_count = 50000, duration_ms = 312 },
      })
      -- The UTC offset depends on the machine's time zone
      local without_offset, offsets = lines[2]:gsub("(%d%d:%d%d:%d%d)[+-]%d%d:%d%d", "%1")
      assert.are.equal(1, offsets, lines[2])
      lines[2] = without_offset
      assert.are.same({
        "-- dev / employees",
        "-- 2026-12-02 14:29:31 • 50,000 rows • 312ms",
        "",
        "SELECT *",
        "FROM employees",
        "LIMIT 50000",
      }, lines)
    end)

    it("shows the error of a failed entry and the counts of a write", function()
      local failed =
        History.preview_lines({ query = "SELECT * FROM nope", datasource = "dev", error = "line 1\nline 2" })
      assert.are.same({ "-- dev", "-- ERROR: line 1", "--   line 2", "", "SELECT * FROM nope" }, failed)

      local write = History.preview_lines({
        query = "DELETE FROM t WHERE id = 1",
        datasource = "dev",
        result = { query_type = "write", affected_rows = 1 },
      })
      assert.are.equal("-- 1 row affected", write[2])
    end)

    it("says when the rows weren't saved or were capped by max_rows", function()
      local omitted = History.preview_lines({ query = "x", result = { row_count = 25, rows_omitted = true } })
      assert.are.equal("-- 25 rows (rows not saved in history)", omitted[2])
      local capped = History.preview_lines({ query = "x", result = { row_count = 1000, truncated = true } })
      assert.are.equal("-- 1,000 rows (max_rows limit)", capped[2])
    end)
  end)

  it("pick hands the picker a SQL preview buffer per entry and deletes them afterwards", function()
    History.save("SELECT 1", "dev", "db", { headers = { "1" }, rows = { { "1" } }, row_count = 1 }, nil)
    History.save("SELECT 2\nFROM t", "dev", "db", nil, "no such table: t")
    local filetype_events = 0
    local group = vim.api.nvim_create_augroup("AbcqlPreviewSpec", { clear = true })
    vim.api.nvim_create_autocmd("FileType", {
      group = group,
      callback = function()
        filetype_events = filetype_events + 1
      end,
    })

    local seen = {}
    local original_select = vim.ui.select
    vim.ui.select = function(items, opts, on_choice)
      assert.are.equal("abcql.history", opts.kind)
      for _, item in ipairs(items) do
        local preview = opts.preview_item(item)
        table.insert(seen, preview.buf)
        -- asked again (the cursor came back): the same buffer
        assert.are.equal(preview.buf, opts.preview_item(item).buf)
      end
      local failed = vim.api.nvim_buf_get_lines(seen[1], 0, -1, false)
      assert.are.equal("-- ERROR: no such table: t", failed[3])
      assert.are.same({ "SELECT 2", "FROM t" }, vim.list_slice(failed, #failed - 1))
      assert.are.equal("sql", vim.bo[seen[1]].filetype)
      on_choice(nil)
    end
    History.pick()
    vim.ui.select = original_select
    vim.api.nvim_del_augroup_by_id(group)

    assert.are.equal(2, #seen)
    assert.are.equal(0, filetype_events)
    vim.wait(100, function()
      return not vim.api.nvim_buf_is_valid(seen[1]) and not vim.api.nvim_buf_is_valid(seen[2])
    end)
    assert.is_false(vim.api.nvim_buf_is_valid(seen[1]))
    assert.is_false(vim.api.nvim_buf_is_valid(seen[2]))
  end)
end)
