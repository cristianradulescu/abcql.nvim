local Storage = require("abcql.history.storage")

describe("History Storage", function()
  local test_dir
  local original_stdpath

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

    it("writes a file older releases decode (vim.fn.json_decode) to the same entry", function()
      local entry = entry_with_rows(3)
      entry.result.rows_omitted = nil
      entry.error = vim.NIL
      local expected = vim.fn.json_decode(vim.fn.json_encode(entry))
      assert.is_true(Storage.write_entry_async(entry))
      assert.is_true(Storage.flush())

      local f = assert(io.open(Storage.get_entry_path(entry.id)))
      local content = f:read("*a")
      f:close()
      assert.are.same(expected, vim.fn.json_decode(content))
      assert.is_nil(content:find("\\/", 1, true))
    end)

    it("truncates to 1000 rows like write_entry", function()
      local entry = entry_with_rows(1001)
      assert.is_true(Storage.write_entry_async(entry))
      assert.is_true(Storage.flush())
      local loaded = Storage.read_entry(entry.id)
      assert.are.equal(1000, #loaded.result.rows)
      assert.is_true(loaded.result.truncated)
      assert.are.equal(1001, loaded.result.original_row_count)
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
