local SQLiteAdapter = require("abcql.db.adapter.sqlite")

describe("SQLiteAdapter", function()
  local adapter

  before_each(function()
    adapter = SQLiteAdapter.new({ path = "/data/app.db", database = "main", options = {} })
  end)

  describe("build_backend_request", function()
    it("sends the sqlite engine and the file path as the database", function()
      local request = adapter:build_backend_request("SELECT 1", { database = "other" })
      assert.are.equal("sqlite", request.engine)
      assert.are.equal("/data/app.db", request.database)
      assert.are.equal("SELECT 1", request.sql)
    end)
  end)

  describe("escaping", function()
    it("wraps identifiers in double quotes, doubling embedded quotes", function()
      assert.are.equal('"users"', adapter:escape_identifier("users"))
      assert.are.equal('"a""b"', adapter:escape_identifier('a"b'))
    end)

    it("doubles single quotes in values", function()
      assert.are.equal("O''Brien", adapter:escape_value("O'Brien"))
    end)
  end)
end)

-- End-to-end against a real database file; needs `make build` but no server.
local backend_path = vim.fn.fnamemodify("bin/abcql-backend", ":p")
local describe_backend = vim.fn.executable(backend_path) == 1 and describe or pending

describe_backend("SQLiteAdapter with abcql-backend", function()
  local path
  local adapter

  local function await(fn)
    local done, value, err = false, nil, nil
    fn(function(v, e)
      done, value, err = true, v, e
    end)
    vim.wait(5000, function()
      return done
    end)
    assert.is_true(done, "timed out")
    return value, err
  end

  before_each(function()
    path = vim.fn.tempname() .. ".db"
    vim.fn.writefile({}, path)
    local parsed = require("abcql.db.connection.dsn").parse_dsn("sqlite://" .. path)
    adapter = SQLiteAdapter.new({ path = parsed.path, database = parsed.database, options = parsed.options })
    for _, sql in ipairs({
      "CREATE TABLE customers (id INTEGER PRIMARY KEY, email TEXT UNIQUE, avatar BLOB)",
      "CREATE TABLE orders (id INTEGER PRIMARY KEY, customer_id INTEGER REFERENCES customers, placed DATE)",
      "CREATE INDEX idx_orders_placed ON orders(placed, customer_id)",
      "INSERT INTO customers (email, avatar) VALUES ('a@x.io', x'CAFE')",
    }) do
      local _, err = adapter:execute_query(sql, nil)
      assert.is_nil(err)
    end
  end)

  after_each(function()
    vim.fn.delete(path)
  end)

  it("introspects through the backend's schema command", function()
    local function schema(op, target)
      local result, err = await(function(cb)
        adapter:schema(op, target, cb)
      end)
      assert.is_nil(err)
      return result
    end

    assert.are.same({ { name = "main", system = false, qualified = '"main"' } }, schema("databases"))
    assert.are.same(
      { "customers", "orders" },
      vim.tbl_map(function(t)
        return t.name
      end, schema("tables", { database = "main" }))
    )
    assert.are.same(
      { name = "placed", type = "DATE", qualified = '"orders"."placed"' },
      schema("columns", { database = "main", table = "orders" })[3]
    )
    -- `REFERENCES customers` without a column resolves to the parent's primary key
    assert.are.same({
      primary_key = { "id" },
      foreign_keys = {
        { column = "customer_id", ref_table = "customers", ref_column = "id", constraint = "orders_fk0" },
      },
    }, schema("constraints", { database = "main", table = "orders" }))
    assert.are.same(
      { { name = "idx_orders_placed", columns = { "placed", "customer_id" }, unique = false } },
      schema("indexes", { database = "main", table = "orders" })
    )

    local snapshot = schema("snapshot")
    assert.are.same({ "main" }, snapshot.databases)
    assert.are.same({ "customers", "orders" }, snapshot.tables.main)
    assert.are.same({ name = "placed", type = "DATE" }, snapshot.columns["main.orders"][3])
    assert.are.same({ "id" }, snapshot.constraints["main.orders"].primary_key)
  end)

  it("runs queries against the file, rendering blobs as hex", function()
    local result = await(function(cb)
      adapter:execute_query('SELECT email, avatar FROM "main"."customers"', nil, cb)
    end)
    assert.are.same({ { "a@x.io", "0xCAFE" } }, result.rows)
  end)
end)
