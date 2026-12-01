describe("Tree.browse_table_data", function()
  local Tree, Query
  local original_execute_async
  local sent

  local function browse(datasource)
    Tree.browse_table_data({
      type = "table",
      name = "user_role",
      metadata = {
        datasource = datasource,
        database_name = "shop",
        table_name = "user_role",
        qualified = "`shop`.`user_role`",
      },
    })
  end

  local function datasource(opts)
    return vim.tbl_extend("force", { name = "dev", adapter = {} }, opts or {})
  end

  before_each(function()
    package.loaded["abcql.config"] = nil
    package.loaded["abcql.history"] = { save = function() end }
    Tree = require("abcql.ui.tree")
    Query = require("abcql.db.query")
    Tree.set_display_fn(function() end)
    sent = nil
    original_execute_async = Query.execute_async
    Query.execute_async = function(_, sql, callback, opts)
      sent = { sql = sql, opts = opts }
      callback({ rows = {} }, nil)
    end
  end)

  after_each(function()
    Query.execute_async = original_execute_async
    package.loaded["abcql.history"] = nil
  end)

  it("bounds the result with the configured auto-LIMIT and lifts max_rows", function()
    require("abcql.config").setup({ query = { max_rows = 200, auto_limit = 5000 } })
    browse(datasource())
    assert.are.equal("SELECT * FROM `shop`.`user_role` LIMIT 5000", sent.sql)
    assert.are.equal(0, sent.opts.max_rows)
    assert.are.equal("shop", sent.opts.database)
  end)

  it("prefers the datasource auto_limit", function()
    require("abcql.config").setup({ query = { auto_limit = 5000 } })
    browse(datasource({ auto_limit = 50 }))
    assert.are.equal("SELECT * FROM `shop`.`user_role` LIMIT 50", sent.sql)
  end)

  it("leaves the max_rows cap in place when auto-LIMIT is disabled", function()
    require("abcql.config").setup({ query = { max_rows = 200, auto_limit = false } })
    browse(datasource())
    assert.are.equal("SELECT * FROM `shop`.`user_role`", sent.sql)
    assert.is_nil(sent.opts.max_rows)
  end)
end)

describe("Tree schema loading", function()
  local Tree, MySQLAdapter
  local original_call, requests, answers

  before_each(function()
    package.loaded["abcql.config"] = nil
    Tree = require("abcql.ui.tree")
    MySQLAdapter = require("abcql.db.adapter.mysql")
    requests, answers = {}, {}
    original_call = require("abcql.backend").call
    require("abcql.backend").call = function(command, request, callback)
      assert.are.equal("schema", command)
      table.insert(requests, { op = request.op, target = request.target })
      callback({ result = answers[request.op] }, nil)
    end
  end)

  after_each(function()
    require("abcql.backend").call = original_call
  end)

  local function datasource_node()
    local ds = { name = "dev", adapter = MySQLAdapter.new({ host = "h", database = "shop" }) }
    return { type = "datasource", name = "dev", level = 0, metadata = { datasource = ds } }
  end

  it("lists databases with the system schemas last, keeping the backend's names", function()
    answers.databases = {
      { name = "sys", system = true, qualified = "`sys`" },
      { name = "shop", system = false, qualified = "`shop`" },
      { name = "information_schema", system = true, qualified = "`information_schema`" },
    }
    local node = datasource_node()
    local ok
    Tree.load_databases(node, function(success)
      ok = success
    end)
    assert.is_true(ok)
    assert.are.same({ op = "databases", target = vim.empty_dict() }, requests[1])
    assert.are.same(
      { "shop", "information_schema", "sys" },
      vim.tbl_map(function(n)
        return n.name
      end, node.children)
    )
    assert.are.equal("`shop`", Tree.qualified_name(node.children[1]))
  end)

  it("loads tables and columns with their qualified names", function()
    answers.tables = {
      { name = "orders", type = "table", qualified = "`shop`.`orders`" },
      { name = "customers", type = "table", qualified = "`shop`.`customers`" },
    }
    answers.columns = { { name = "id", type = "int", qualified = "`customers`.`id`" } }
    local db = {
      type = "database",
      name = "shop",
      level = 1,
      metadata = { datasource = datasource_node().metadata.datasource, database_name = "shop" },
    }
    Tree.load_tables(db, function() end)
    assert.are.same({ op = "tables", target = { database = "shop" } }, requests[1])
    local customers = db.children[1]
    assert.are.equal("customers", customers.name)
    assert.are.equal("`shop`.`customers`", Tree.qualified_name(customers))

    Tree.load_columns(customers, function() end)
    assert.are.same({ op = "columns", target = { database = "shop", table = "customers" } }, requests[2])
    assert.are.equal("`customers`.`id`", Tree.qualified_name(customers.children[1]))
    assert.are.equal("int", customers.children[1].metadata.column_type)
  end)

  it("shows the keys and indexes the backend reports", function()
    answers.constraints = {
      primary_key = { "id" },
      foreign_keys = { { column = "customer_id", ref_table = "customers", ref_column = "id", constraint = "fk" } },
    }
    answers.indexes = { { name = "idx_placed", columns = { "placed", "id" }, unique = true } }
    local ds = datasource_node().metadata.datasource
    local meta = { datasource = ds, database_name = "shop", table_name = "orders" }
    local constraints = { type = "constraints_folder", name = "Constraints", level = 3, metadata = meta }
    local indexes = { type = "indexes_folder", name = "Indexes", level = 3, metadata = meta }
    Tree.load_constraints(constraints, function() end)
    Tree.load_indexes(indexes, function() end)
    assert.are.same(
      { "PK: id", "FK: customer_id → customers.id" },
      vim.tbl_map(function(n)
        return n.name
      end, constraints.children)
    )
    assert.are.equal("UNIQUE idx_placed (placed, id)", indexes.children[1].name)
  end)

  it("reports a failed load", function()
    require("abcql.backend").call = function(_, _, callback)
      callback(nil, "Access denied")
    end
    local original_notify = vim.notify
    local notified
    vim.notify = function(msg)
      notified = msg
    end
    local ok
    Tree.load_databases(datasource_node(), function(success)
      ok = success
    end)
    vim.notify = original_notify
    assert.is_false(ok)
    assert.are.equal("Error loading databases: Access denied", notified)
  end)
end)
