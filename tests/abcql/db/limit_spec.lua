describe("Limit", function()
  local Limit

  before_each(function()
    package.loaded["abcql.db.limit"] = nil
    Limit = require("abcql.db.limit")
  end)

  describe("for_datasource", function()
    after_each(function()
      package.loaded["abcql.config"] = nil
    end)

    it("prefers the datasource flag", function()
      assert.are.equal(10, Limit.for_datasource({ name = "x", auto_limit = 10 }))
      assert.are.equal(0, Limit.for_datasource({ name = "x", auto_limit = false }))
    end)

    it("falls back to query.auto_limit, then max_rows", function()
      package.loaded["abcql.config"] = { query = { auto_limit = 25, max_rows = 7 } }
      assert.are.equal(25, Limit.for_datasource({ name = "x" }))
      package.loaded["abcql.config"] = { query = { max_rows = 7 } }
      assert.are.equal(7, Limit.for_datasource({ name = "x" }))
      package.loaded["abcql.config"] = { query = { max_rows = 0 } }
      assert.are.equal(0, Limit.for_datasource({ name = "x" }))
      package.loaded["abcql.config"] = { query = {} }
      assert.are.equal(1000, Limit.for_datasource(nil))
    end)
  end)
end)
