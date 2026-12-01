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
end)
