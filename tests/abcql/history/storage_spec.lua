local Storage = require("abcql.history.storage")

describe("History Storage", function()
  local test_dir
  local original_stdpath

  local function read(path)
    local f = assert(io.open(path))
    local content = f:read("*a")
    f:close()
    return content
  end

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
  end)

  after_each(function()
    Storage.flush()

    -- Restore stdpath
    vim.fn.stdpath = original_stdpath

    -- Clean up test directory
    vim.fn.delete(test_dir, "rf")
  end)

  describe("get_history_dir", function()
    it("should return path under stdpath data directory", function()
      local dir = Storage.get_history_dir()
      assert.are.equal(test_dir .. "/abcql/query_history", dir)
    end)
  end)

  describe("ensure_dir", function()
    it("should create directory if it does not exist", function()
      local ok, err = Storage.ensure_dir()
      assert.is_true(ok)
      assert.is_nil(err)
      assert.are.equal(1, vim.fn.isdirectory(Storage.get_history_dir()))
    end)

    it("should succeed if directory already exists", function()
      Storage.ensure_dir()
      local ok, err = Storage.ensure_dir()
      assert.is_true(ok)
      assert.is_nil(err)
    end)

    it("creates the directory 0700 and tightens an existing one", function()
      assert.is_true(Storage.ensure_dir())
      local dir = Storage.get_history_dir()
      assert.are.equal("rwx------", vim.fn.getfperm(dir))

      vim.uv.fs_chmod(dir, 493) -- 0755, as older versions created it
      assert.is_true(Storage.ensure_dir())
      assert.are.equal("rwx------", vim.fn.getfperm(dir))
    end)
  end)

  describe("file permissions", function()
    it("writes entries 0600", function()
      local id = Storage.generate_id()
      assert.is_true(
        Storage.write_entry({ id = id, query = "SELECT 1", result = { headers = { "1" }, rows = { { "1" } } } })
      )
      assert.are.equal("rw-------", vim.fn.getfperm(Storage.get_entry_path(id)))
      assert.are.equal("rw-------", vim.fn.getfperm(Storage.get_rows_path(id)))
    end)
  end)

  describe("generate_id", function()
    it("should generate unique IDs", function()
      local id1 = Storage.generate_id()
      local id2 = Storage.generate_id()

      assert.is_string(id1)
      assert.is_string(id2)
      -- IDs should match pattern YYYYMMDD_HHMMSS_XXXXXX
      assert.is_truthy(id1:match("^%d%d%d%d%d%d%d%d_%d%d%d%d%d%d_%d%d%d%d%d%d$"))
    end)

    it("generates ids that sort in creation order", function()
      local ids = {}
      for i = 1, 200 do
        ids[i] = Storage.generate_id()
      end
      local sorted = vim.deepcopy(ids)
      table.sort(sorted)
      assert.are.same(ids, sorted)
      assert.are.equal(200, #vim.tbl_keys(vim.iter(ids):fold({}, function(set, id)
        set[id] = true
        return set
      end)))
    end)
  end)

  describe("write_entry and read_entry", function()
    it("should write and read an entry", function()
      local entry = {
        id = Storage.generate_id(),
        timestamp = os.time(),
        query = "SELECT * FROM users",
        datasource = "test_db",
        database = "mydb",
        result = {
          headers = { "id", "name" },
          rows = { { 1, "Alice" }, { 2, "Bob" } },
          row_count = 2,
        },
        error = nil,
      }

      local ok, err = Storage.write_entry(entry)
      assert.is_true(ok)
      assert.is_nil(err)

      local loaded, load_err = Storage.read_entry(entry.id)
      assert.is_nil(load_err)
      assert.is_not_nil(loaded)
      assert.are.equal(entry.id, loaded.id)
      assert.are.equal(entry.query, loaded.query)
      assert.are.equal(entry.datasource, loaded.datasource)
      assert.are.equal(2, #loaded.result.rows)
    end)

    it("should handle entries with errors", function()
      local entry = {
        id = Storage.generate_id(),
        timestamp = os.time(),
        query = "SELECT * FROM nonexistent",
        datasource = "test_db",
        database = "mydb",
        result = nil,
        error = "Table does not exist",
      }

      local ok, err = Storage.write_entry(entry)
      assert.is_true(ok)
      assert.is_nil(err)

      local loaded = Storage.read_entry(entry.id)
      assert.are.equal("Table does not exist", loaded.error)
      assert.is_nil(loaded.result)
    end)

    it("should return error for non-existent entry", function()
      local loaded, err = Storage.read_entry("nonexistent_id")
      assert.is_nil(loaded)
      assert.is_not_nil(err)
    end)

    it("keeps typed NULLs as null, and the text 'NULL' as text", function()
      local entry = {
        id = Storage.generate_id(),
        query = "SELECT a, b",
        result = { headers = { "a", "b" }, rows = { { vim.NIL, "NULL" } }, row_count = 1, typed_nulls = true },
      }
      assert.is_true(Storage.write_entry(entry))
      local loaded = Storage.read_entry(entry.id)
      assert.are.same({ { vim.NIL, "NULL" } }, loaded.result.rows)
      assert.is_true(loaded.result.typed_nulls)
    end)

    it("reads the 'NULL' text of an entry from before typed NULLs as SQL NULL", function()
      local entry = {
        id = Storage.generate_id(),
        query = "SELECT a",
        result = { headers = { "a" }, rows = { { "NULL" }, { "x" } }, row_count = 2 },
      }
      assert.is_true(Storage.write_entry(entry))
      local loaded = Storage.read_entry(entry.id)
      assert.are.same({ { vim.NIL }, { "x" } }, loaded.result.rows)
      assert.is_true(loaded.result.typed_nulls)
    end)
  end)

  describe("rows file", function()
    local function write_entry(n)
      local rows = {}
      for i = 1, n do
        rows[i] = { tostring(i) }
      end
      local entry = {
        id = Storage.generate_id(),
        query = "SELECT id FROM t",
        datasource = "dev",
        result = { headers = { "id" }, rows = rows, row_count = n, duration_ms = 12, typed_nulls = true },
      }
      assert.is_true(Storage.write_entry(entry))
      return entry
    end

    it("is not read when the rows are left out", function()
      local entry = write_entry(3)
      os.remove(Storage.get_rows_path(entry.id))

      local summary, err = Storage.read_entry(entry.id, { rows = false })
      assert.is_nil(err)
      assert.are.equal("SELECT id FROM t", summary.query)
      assert.are.equal(3, summary.result.row_count)
      assert.are.equal(12, summary.result.duration_ms)
      assert.is_nil(summary.result.rows)
      assert.is_nil(summary.result.rows_file)
      assert.is_nil(summary.result.rows_omitted)

      local loaded, load_err = Storage.read_entry(entry.id)
      assert.is_nil(loaded)
      assert.matches("Failed to open history rows file", load_err)
    end)

    it("is not written for an entry without rows", function()
      local entry = {
        id = Storage.generate_id(),
        query = "SELECT 1",
        result = { headers = { "1" }, rows = {}, row_count = 1, rows_omitted = true },
      }
      assert.is_true(Storage.write_entry(entry))
      assert.is_nil(vim.uv.fs_stat(Storage.get_rows_path(entry.id)))
      local loaded = Storage.read_entry(entry.id)
      assert.are.same({}, loaded.result.rows)
      assert.is_true(loaded.result.rows_omitted)
    end)

    it("isn't listed as an entry", function()
      local entry = write_entry(1)
      assert.is_not_nil(vim.uv.fs_stat(Storage.get_rows_path(entry.id)))
      assert.are.same({ entry.id }, Storage.list_entries())
    end)

    it("lives in a private subdirectory", function()
      local entry = write_entry(2)
      assert.are.equal(Storage.get_history_dir() .. "/rows/" .. entry.id .. ".json", Storage.get_rows_path(entry.id))
      assert.are.equal("rwx------", vim.fn.getfperm(Storage.get_rows_dir()))
    end)

    it("is deleted with its entry", function()
      local entry = write_entry(1)
      assert.is_true(Storage.delete_entry(entry.id))
      assert.is_nil(vim.uv.fs_stat(Storage.get_entry_path(entry.id)))
      assert.is_nil(vim.uv.fs_stat(Storage.get_rows_path(entry.id)))
    end)

    it("is removed when pruned, and by clear_all also without its entry", function()
      local old = write_entry(1)
      local new = write_entry(1)
      assert.are.equal(1, Storage.prune(1))
      assert.is_nil(vim.uv.fs_stat(Storage.get_rows_path(old.id)))
      assert.is_not_nil(vim.uv.fs_stat(Storage.get_rows_path(new.id)))

      -- an entry file lost between the two writes leaves its rows file behind
      os.remove(Storage.get_entry_path(new.id))
      assert.are.equal(0, Storage.clear_all())
      assert.are.same({}, vim.fn.readdir(Storage.get_rows_dir()))
    end)

    it("is removed when the entry file can't be written", function()
      local fs = require("abcql.fs")
      local original = fs.write_private
      fs.write_private = function(path, content)
        if path:find("/rows/", 1, true) then
          return original(path, content)
        end
        return false, "disk full"
      end
      local ok, err =
        Storage.write_entry({ id = "20250101_100000_000001", query = "x", result = { rows = { { "1" } } } })
      fs.write_private = original
      assert.is_false(ok)
      assert.are.equal("disk full", err)
      assert.are.same({ "rows" }, vim.fn.readdir(Storage.get_history_dir()))
      assert.are.same({}, vim.fn.readdir(Storage.get_rows_dir()))
    end)
  end)

  describe("write_entry_async", function()
    local function entry_with_rows(n)
      local rows = {}
      for i = 1, n do
        rows[i] = { tostring(i), "name/" .. i, "NULL" }
      end
      return {
        id = Storage.generate_id(),
        timestamp = os.time(),
        query = "SELECT * FROM users",
        datasource = "test_db",
        database = "mydb",
        result = { headers = { "id", "name", "note" }, rows = rows, row_count = n },
      }
    end

    it("serves the entry from memory until its file is written", function()
      local entry = entry_with_rows(2)
      local done
      assert.is_true(Storage.write_entry_async(entry, function(ok, err)
        done = { ok = ok, err = err }
      end))

      -- readable and listed right away, before the file exists
      assert.is_nil(vim.uv.fs_stat(Storage.get_entry_path(entry.id)))
      assert.are.same({ entry.id }, Storage.list_entries())
      assert.are.equal("name/2", Storage.read_entry(entry.id).result.rows[2][2])

      assert.is_true(Storage.flush())
      assert.is_true(done.ok, done.err)
      assert.are.equal("rw-------", vim.fn.getfperm(Storage.get_entry_path(entry.id)))
      assert.are.same({ entry.id }, Storage.list_entries())
      assert.are.equal("name/2", Storage.read_entry(entry.id).result.rows[2][2])
    end)

    it("writes the rows to their own file and the rest to the entry file", function()
      local entry = entry_with_rows(3)
      entry.error = vim.NIL
      local rows = vim.fn.json_decode(vim.fn.json_encode(entry.result.rows))
      local expected = vim.fn.json_decode(vim.fn.json_encode(entry))
      expected.result.rows = nil
      expected.result.rows_file = true
      assert.is_true(Storage.write_entry_async(entry))
      assert.is_true(Storage.flush())

      -- the saved entry itself is not modified
      assert.are.equal(3, #entry.result.rows)
      assert.is_nil(entry.result.rows_file)

      local content = read(Storage.get_entry_path(entry.id))
      assert.are.same(expected, vim.fn.json_decode(content))
      assert.is_nil(content:find("\\/", 1, true))
      assert.are.same(rows, vim.fn.json_decode(read(Storage.get_rows_path(entry.id))))
      assert.are.equal("rw-------", vim.fn.getfperm(Storage.get_rows_path(entry.id)))
    end)

    it("keeps every row", function()
      local entry = entry_with_rows(2500)
      assert.is_true(Storage.write_entry_async(entry))
      assert.is_true(Storage.flush())
      local loaded = Storage.read_entry(entry.id)
      assert.are.equal(2500, #loaded.result.rows)
      assert.are.same({ "2500", "name/2500", vim.NIL }, loaded.result.rows[2500])
      assert.is_nil(loaded.result.truncated)
      assert.is_nil(loaded.result.rows_file)
    end)

    it("serves a pending entry without its rows when asked to", function()
      local entry = entry_with_rows(2)
      assert.is_true(Storage.write_entry_async(entry))
      local summary = Storage.read_entry(entry.id, { rows = false })
      assert.is_nil(summary.result.rows)
      assert.are.equal(2, summary.result.row_count)
      assert.are.equal(2, #entry.result.rows)
    end)

    it("drops the pending entry when the write fails", function()
      local entry = entry_with_rows(1)
      assert.is_true(Storage.ensure_dir())
      local original = require("abcql.fs").write_private_async
      require("abcql.fs").write_private_async = function(_, _, callback)
        vim.schedule(function()
          callback(false, "disk full")
        end)
      end
      local result
      Storage.write_entry_async(entry, function(ok, err)
        result = { ok = ok, err = err }
      end)
      require("abcql.fs").write_private_async = original

      assert.are.same({ entry.id }, Storage.list_entries())
      assert.is_true(Storage.flush())
      assert.are.same({ ok = false, err = "disk full" }, result)
      assert.are.same({}, Storage.list_entries())
    end)

    it("clear_all waits for pending writes, so nothing comes back", function()
      Storage.write_entry_async(entry_with_rows(1))
      Storage.write_entry_async(entry_with_rows(1))
      assert.are.equal(2, Storage.clear_all())
      vim.wait(50)
      assert.are.same({}, Storage.list_entries())
    end)
  end)

  describe("list_entries", function()
    it("should return empty list when no entries exist", function()
      Storage.ensure_dir()
      local entries = Storage.list_entries()
      assert.are.equal(0, #entries)
    end)

    it("should return entries sorted newest first", function()
      local entry1 = {
        id = "20250101_100000_001",
        timestamp = os.time(),
        query = "SELECT 1",
        datasource = "test",
      }
      local entry2 = {
        id = "20250101_100001_001",
        timestamp = os.time(),
        query = "SELECT 2",
        datasource = "test",
      }
      local entry3 = {
        id = "20250101_100002_001",
        timestamp = os.time(),
        query = "SELECT 3",
        datasource = "test",
      }

      Storage.write_entry(entry1)
      Storage.write_entry(entry2)
      Storage.write_entry(entry3)

      local entries = Storage.list_entries()
      assert.are.equal(3, #entries)
      -- Newest first
      assert.are.equal("20250101_100002_001", entries[1])
      assert.are.equal("20250101_100001_001", entries[2])
      assert.are.equal("20250101_100000_001", entries[3])
    end)
  end)

  describe("delete_entry", function()
    it("should delete an existing entry", function()
      local entry = {
        id = Storage.generate_id(),
        timestamp = os.time(),
        query = "SELECT 1",
        datasource = "test",
      }

      Storage.write_entry(entry)
      assert.are.equal(1, #Storage.list_entries())

      local ok = Storage.delete_entry(entry.id)
      assert.is_true(ok)
      assert.are.equal(0, #Storage.list_entries())
    end)
  end)

  describe("prune", function()
    it("should keep only the most recent entries", function()
      for i = 1, 5 do
        local entry = {
          id = string.format("20250101_10000%d_001", i),
          timestamp = os.time(),
          query = "SELECT " .. i,
          datasource = "test",
        }
        Storage.write_entry(entry)
      end

      assert.are.equal(5, #Storage.list_entries())

      local deleted = Storage.prune(3)
      assert.are.equal(2, deleted)
      assert.are.equal(3, #Storage.list_entries())

      -- Check that newest entries are kept
      local entries = Storage.list_entries()
      assert.are.equal("20250101_100005_001", entries[1])
      assert.are.equal("20250101_100004_001", entries[2])
      assert.are.equal("20250101_100003_001", entries[3])
    end)

    it("should do nothing if under limit", function()
      local entry = {
        id = Storage.generate_id(),
        timestamp = os.time(),
        query = "SELECT 1",
        datasource = "test",
      }
      Storage.write_entry(entry)

      local deleted = Storage.prune(10)
      assert.are.equal(0, deleted)
      assert.are.equal(1, #Storage.list_entries())
    end)
  end)

  describe("clear_all", function()
    it("should delete all entries", function()
      for i = 1, 3 do
        local entry = {
          id = Storage.generate_id(),
          timestamp = os.time(),
          query = "SELECT " .. i,
          datasource = "test",
        }
        Storage.write_entry(entry)
      end

      assert.are.equal(3, #Storage.list_entries())

      local deleted = Storage.clear_all()
      assert.are.equal(3, deleted)
      assert.are.equal(0, #Storage.list_entries())
    end)
  end)
end)
