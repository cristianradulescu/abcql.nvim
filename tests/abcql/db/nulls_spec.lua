local Nulls = require("abcql.db.nulls")

describe("abcql.db.nulls", function()
  it("tells SQL NULL from the text 'NULL'", function()
    assert.is_true(Nulls.is_null(nil))
    assert.is_true(Nulls.is_null(vim.NIL))
    assert.is_false(Nulls.is_null("NULL"))
    assert.equals("NULL", Nulls.text(vim.NIL))
    assert.equals("NULL", Nulls.text("NULL"))
    assert.equals("42", Nulls.text(42))
  end)

  it("marks the cells the backend listed, leaving the text 'NULL' alone", function()
    local result = { rows = { { "1", "NULL" }, { "NULL", "x" } } }
    Nulls.apply(result, { { 1, 0 } })
    assert.are.same({ { "1", "NULL" }, { vim.NIL, "x" } }, result.rows)
    assert.is_true(result.typed_nulls)
  end)

  it("ignores pairs outside the rows", function()
    local result = { rows = { { "a" } } }
    Nulls.apply(result, { { 5, 0 } })
    assert.are.same({ { "a" } }, result.rows)
  end)

  it("reads every 'NULL' text as SQL NULL without a list (older backend or history)", function()
    local result = { rows = { { "1", "NULL" } } }
    Nulls.apply(result, nil)
    assert.are.same({ { "1", vim.NIL } }, result.rows)
  end)

  it("ensure converts an untyped result once", function()
    local result = { rows = { { "NULL" } } }
    Nulls.ensure(result)
    assert.are.same({ { vim.NIL } }, result.rows)
    local typed = { rows = { { "NULL" } }, typed_nulls = true }
    Nulls.ensure(typed)
    assert.are.same({ { "NULL" } }, typed.rows)
    assert.is_nil(Nulls.ensure(nil))
    assert.equals("error", Nulls.ensure("error"))
  end)
end)
