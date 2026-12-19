local Errors = require("abcql.db.errors")

describe("abcql.db.errors", function()
  describe("parse", function()
    it("splits a MySQL error into code, SQLSTATE and message", function()
      assert.same(
        { code = 1327, sqlstate = "42000", message = "Undeclared variable: z" },
        Errors.parse("Error 1327 (42000): Undeclared variable: z")
      )
    end)

    it("keeps a prefix in front of the message", function()
      assert.same(
        { code = 1317, sqlstate = "70100", message = "cancelled: Query execution was interrupted" },
        Errors.parse("cancelled: Error 1317 (70100): Query execution was interrupted")
      )
    end)

    it("reads a code without a SQLSTATE", function()
      assert.same({ code = 1045, message = "Access denied" }, Errors.parse("Error 1045: Access denied"))
    end)

    it("leaves any other text as the message", function()
      assert.same({ message = "Query cancelled" }, Errors.parse("Query cancelled"))
    end)
  end)

  describe("locate", function()
    local sql = "SELECT *\nFROM employees e\nLIMIT z"

    it("finds a reported name that occurs once", function()
      assert.same({ line = 2, col = 6, length = 1 }, Errors.locate("Undeclared variable: z", sql))
    end)

    it("finds an unknown column by its last part, case-insensitively", function()
      local spot = Errors.locate("Unknown column 'e.Salary' in 'field list'", "SELECT e.salary FROM t e")
      assert.same({ line = 0, col = 9, length = 6 }, spot)
    end)

    it("finds a missing table without its database", function()
      local spot = Errors.locate("Table 'shop.nope' doesn't exist", "select 1 from nope")
      assert.same({ line = 0, col = 14, length = 4 }, spot)
    end)

    it("gives nothing for a name that occurs several times or not as a whole word", function()
      assert.is_nil(Errors.locate("Unknown column 'a' in 'where clause'", "select a from t where a = 1"))
      assert.is_nil(Errors.locate("Undeclared variable: z", "select zz"))
    end)

    it("uses the line and snippet of a syntax error", function()
      local spot = Errors.locate(
        "You have an error in your SQL syntax; check the manual that corresponds to your MySQL server version for the right syntax to use near 'FORM t' at line 2",
        "SELECT a\n  FORM t"
      )
      assert.same({ line = 1, col = 2, length = 4 }, spot)
    end)

    it("points at the end of a statement that stops too early", function()
      assert.same({ line = 0, col = 12, length = 1 }, Errors.locate("... near '' at line 1", "select * from"))
    end)

    it("gives nothing for a message without a position", function()
      assert.is_nil(Errors.locate("Lock wait timeout exceeded", sql))
      assert.is_nil(Errors.locate("... near 'x' at line 9", sql))
    end)
  end)
end)
