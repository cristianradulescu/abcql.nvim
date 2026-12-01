local Cache = require("abcql.lsp.cache")

describe("Cache", function()
  local cache

  --- An adapter whose `schema("snapshot")` answers `snapshot` (or `err`)
  local function snapshot_adapter(snapshot, err)
    return {
      requested = {},
      schema = function(self, op, target, callback)
        table.insert(self.requested, { op = op, target = target })
        if err then
          callback(nil, err)
        else
          callback(
            vim.tbl_extend("keep", snapshot or {}, {
              databases = {},
              tables = {},
              columns = {},
              constraints = {},
              errors = {},
              loaded_at = 1700000000,
            }),
            nil
          )
        end
      end,
    }
  end

  before_each(function()
    cache = Cache.new()
  end)

  describe("new", function()
    it("should create a new cache instance", function()
      assert.is_not_nil(cache)
      assert.is_table(cache.caches)
    end)

    it("should start with empty caches", function()
      assert.are.same({}, cache.caches)
    end)
  end)

  describe("has_cache", function()
    it("should return false for non-existent datasource", function()
      assert.is_false(cache:has_cache("test_ds"))
    end)

    it("should return true after loading schema", function()
      -- Create a minimal mock adapter
      local mock_adapter = snapshot_adapter()

      cache:load_schema("test_ds", mock_adapter, function() end)
      assert.is_true(cache:has_cache("test_ds"))
    end)
  end)

  describe("get_databases", function()
    it("should return nil for non-existent datasource", function()
      local result = cache:get_databases("test_ds")
      assert.is_nil(result)
    end)

    it("should return databases after loading", function()
      local mock_adapter = snapshot_adapter({ databases = { "db1", "db2" }, tables = { db1 = {}, db2 = {} } })

      cache:load_schema("test_ds", mock_adapter, function()
        local databases = cache:get_databases("test_ds")
        assert.are.same({ "db1", "db2" }, databases)
      end)
    end)
  end)

  describe("get_tables", function()
    it("should return nil for non-existent datasource", function()
      local result = cache:get_tables("test_ds", "db1")
      assert.is_nil(result)
    end)

    it("should return nil for non-existent database", function()
      cache.caches["test_ds"] = {
        databases = {},
        tables = {},
        columns = {},
        metadata = { loaded_at = os.time() },
      }

      local result = cache:get_tables("test_ds", "db1")
      assert.is_nil(result)
    end)
  end)

  describe("get_columns", function()
    it("should return nil for non-existent datasource", function()
      local result = cache:get_columns("test_ds", "db1", "table1")
      assert.is_nil(result)
    end)

    it("should return nil for non-existent table", function()
      cache.caches["test_ds"] = {
        databases = {},
        tables = {},
        columns = {},
        metadata = { loaded_at = os.time() },
      }

      local result = cache:get_columns("test_ds", "db1", "table1")
      assert.is_nil(result)
    end)
  end)

  describe("clear", function()
    it("should clear cache for a datasource", function()
      cache.caches["test_ds"] = {
        databases = {},
        tables = {},
        columns = {},
        metadata = { loaded_at = os.time() },
      }

      cache:clear("test_ds")
      assert.is_false(cache:has_cache("test_ds"))
    end)

    it("should not affect other datasource caches", function()
      cache.caches["test_ds1"] = {
        databases = {},
        tables = {},
        columns = {},
        metadata = { loaded_at = os.time() },
      }
      cache.caches["test_ds2"] = {
        databases = {},
        tables = {},
        columns = {},
        metadata = { loaded_at = os.time() },
      }

      cache:clear("test_ds1")
      assert.is_false(cache:has_cache("test_ds1"))
      assert.is_true(cache:has_cache("test_ds2"))
    end)
  end)

  describe("get_metadata", function()
    it("should return nil for non-existent datasource", function()
      local result = cache:get_metadata("test_ds")
      assert.is_nil(result)
    end)

    it("should return metadata after loading", function()
      local mock_adapter = snapshot_adapter()

      cache:load_schema("test_ds", mock_adapter, function()
        local metadata = cache:get_metadata("test_ds")
        assert.is_not_nil(metadata)
        assert.is_not_nil(metadata.loaded_at)
        assert.is_true(metadata.loaded_at > 0)
      end)
    end)
  end)

  describe("load_schema", function()
    it("should handle empty databases list", function()
      local mock_adapter = snapshot_adapter()

      local callback_called = false
      cache:load_schema("test_ds", mock_adapter, function(err)
        callback_called = true
        assert.is_nil(err)
      end)

      assert.is_true(callback_called)
    end)

    it("should handle database loading error", function()
      local mock_adapter = snapshot_adapter(nil, "Connection failed")

      local callback_called = false
      cache:load_schema("test_ds", mock_adapter, function(err)
        callback_called = true
        assert.is_not_nil(err)
        assert.is_true(err:find("Failed to load databases") ~= nil)
      end)

      assert.is_true(callback_called)
    end)
  end)

  describe("snapshot loading", function()
    it("fills the cache from one snapshot call", function()
      local adapter = snapshot_adapter({
        databases = { "db" },
        tables = { db = { "a", "b" } },
        columns = { ["db.a"] = { { name = "id", type = "int" } }, ["db.b"] = {} },
        constraints = { ["db.a"] = { primary_key = { "id" }, foreign_keys = {} } },
      })
      local done = false
      cache:load_schema("ds", adapter, function(err)
        assert.is_nil(err)
        done = true
      end)
      assert.is_true(done)
      assert.are.same({ { op = "snapshot", target = nil } }, adapter.requested)
      assert.are.same({ "db" }, cache:get_databases("ds"))
      assert.are.same({ "a", "b" }, cache:get_tables("ds", "db"))
      assert.are.same({ { name = "id", type = "int" } }, cache:get_columns("ds", "db", "a"))
      assert.are.same({}, cache:get_columns("ds", "db", "b"))
      assert.are.same({ "id" }, cache:get_constraints("ds", "db", "a").primary_key)
      assert.is_nil(cache:get_constraints("ds", "db", "b"))
      assert.are.equal(1700000000, cache:get_metadata("ds").loaded_at)
    end)

    it("reports the first failed database in order and keeps what loaded", function()
      local adapter = snapshot_adapter({
        databases = { "a", "b", "c" },
        tables = { a = { "t" } },
        columns = { ["a.t"] = { { name = "x", type = "int" } } },
        errors = {
          c = "Failed to load tables for database 'c': boom",
          b = "Failed to load columns for database 'b': denied",
        },
      })
      local err_seen
      cache:load_schema("ds", adapter, function(err)
        err_seen = err
      end)
      assert.are.equal("Failed to load columns for database 'b': denied", err_seen)
      assert.are.same({ { name = "x", type = "int" } }, cache:get_columns("ds", "a", "t"))
    end)

    it("exists empty while the snapshot loads", function()
      cache:load_schema("ds", { schema = function() end }, function() end)
      assert.is_true(cache:has_cache("ds"))
      assert.are.same({}, cache:get_databases("ds"))
    end)
  end)

  describe("find_table / case-insensitive lookups", function()
    before_each(function()
      cache.caches["ds"] = {
        databases = { "Shop" },
        tables = { Shop = { "Employees" } },
        columns = { ["Shop.Employees"] = { { name = "id", type = "int" } } },
        constraints = {},
        metadata = { loaded_at = 0 },
      }
    end)

    it("finds tables regardless of case", function()
      local db, tbl = cache:find_table("ds", "EMPLOYEES")
      assert.are.equal("Shop", db)
      assert.are.equal("Employees", tbl)
      assert.is_nil((cache:find_table("ds", "employees", "other")))
    end)

    it("resolves columns with a differently cased name", function()
      assert.are.same({ { name = "id", type = "int" } }, cache:get_columns("ds", "shop", "employees"))
    end)
  end)
end)
