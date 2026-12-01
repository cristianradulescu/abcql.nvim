local MySQLAdapter = require("abcql.db.adapter.mysql")

describe("MySQLAdapter", function()
  local adapter

  before_each(function()
    adapter = MySQLAdapter.new({
      host = "localhost",
      port = 3306,
      user = "testuser",
      password = "testpass",
      database = "testdb",
    })
  end)

  describe("new", function()
    it("should create a new MySQL adapter instance", function()
      assert.is_not_nil(adapter)
      assert.is_table(adapter.config)
    end)

    it("should inherit from base Adapter", function()
      local Adapter = require("abcql.db.adapter.base")
      assert.is_not_nil(getmetatable(getmetatable(adapter)).__index)
      assert.are.equal(Adapter, getmetatable(getmetatable(adapter)).__index)
    end)
  end)

  describe("ENGINE", function()
    it("should be 'mysql'", function()
      assert.are.equal("mysql", MySQLAdapter.ENGINE)
    end)

    it("should be used by build_backend_request", function()
      local request = adapter:build_backend_request("SELECT 1", {})
      assert.are.equal("mysql", request.engine)
    end)
  end)

  describe("escape_identifier", function()
    it("should wrap identifier in backticks", function()
      local result = adapter:escape_identifier("table_name")
      assert.are.equal("`table_name`", result)
    end)

    it("should escape backticks within identifier", function()
      local result = adapter:escape_identifier("table`name")
      assert.are.equal("`table``name`", result)
    end)

    it("should handle multiple backticks", function()
      local result = adapter:escape_identifier("ta`ble`na`me")
      assert.are.equal("`ta``ble``na``me`", result)
    end)

    it("should handle empty identifier", function()
      local result = adapter:escape_identifier("")
      assert.are.equal("``", result)
    end)

    it("should handle special characters", function()
      local result = adapter:escape_identifier("table-with-dashes")
      assert.are.equal("`table-with-dashes`", result)
    end)
  end)

  describe("escape_value", function()
    it("should escape single quotes by doubling them", function()
      local result = adapter:escape_value("O'Reilly")
      assert.are.equal("O''Reilly", result)
    end)

    it("should handle multiple quotes", function()
      local result = adapter:escape_value("It's a 'test' value")
      assert.are.equal("It''s a ''test'' value", result)
    end)

    it("should handle consecutive quotes", function()
      local result = adapter:escape_value("test''value")
      assert.are.equal("test''''value", result)
    end)

    it("should handle empty string", function()
      local result = adapter:escape_value("")
      assert.are.equal("", result)
    end)

    it("should not modify strings without quotes", function()
      local result = adapter:escape_value("normal value")
      assert.are.equal("normal value", result)
    end)
  end)
end)
