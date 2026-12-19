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
      { name = "order_totals", type = "view", qualified = "`shop`.`order_totals`" },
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
    assert.are.equal("table", customers.metadata.table_type)
    assert.are.equal("view", db.children[2].metadata.table_type)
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

  it("folds keys and indexes into one node under the columns", function()
    answers.columns = { { name = "id", type = "int", qualified = "`orders`.`id`" } }
    answers.constraints = { primary_key = { "id" }, foreign_keys = {} }
    answers.indexes = { { name = "idx_placed", columns = { "placed" }, unique = false } }
    local ds = datasource_node().metadata.datasource
    local orders = { type = "table", name = "orders", level = 2, metadata = { datasource = ds, table_name = "orders" } }
    Tree.load_columns(orders, function() end)
    local keys = orders.children[2]
    assert.are.equal("keys_folder", keys.type)
    assert.are.equal(2, #orders.children)
    local loaded
    Tree.load_keys(keys, function(ok)
      loaded = ok
    end)
    assert.is_true(loaded)
    assert.are.same(
      { "PK: id", "idx_placed (placed)" },
      vim.tbl_map(function(n)
        return n.name
      end, keys.children)
    )
    assert.are.equal(4, keys.children[1].level)
  end)

  it("describes a table with its columns, keys and indexes", function()
    answers.columns = {
      { name = "id", type = "int", qualified = "`orders`.`id`" },
      { name = "customer_id", type = "int", qualified = "`orders`.`customer_id`" },
      { name = "placed", type = "date", qualified = "`orders`.`placed`" },
    }
    answers.constraints = {
      primary_key = { "id" },
      foreign_keys = { { column = "customer_id", ref_table = "customers", ref_column = "id", constraint = "fk" } },
    }
    answers.indexes = { { name = "idx_placed", columns = { "placed", "id" }, unique = true } }
    local ds = datasource_node().metadata.datasource
    local node = {
      type = "table",
      name = "orders",
      level = 2,
      metadata = { datasource = ds, database_name = "shop", table_name = "orders" },
    }
    local lines, err
    Tree.describe(node, function(l, e)
      lines, err = l, e
    end)
    assert.is_nil(err)
    assert.are.same({
      "**shop.orders** (table, 3 columns)",
      "",
      "| column | type | |",
      "|---|---|---|",
      "| `id` | int | PK |",
      "| `customer_id` | int | FK → customers.id |",
      "| `placed` | date |  |",
      "",
      "**Indexes**",
      "",
      "- `idx_placed` (placed, id) unique",
    }, lines)
    local target = { database = "shop", table = "orders" }
    assert.are.same({
      { op = "columns", target = target },
      { op = "constraints", target = target },
      { op = "indexes", target = target },
    }, requests)
  end)

  it("describes a column with its keys", function()
    answers.constraints = {
      primary_key = { "id" },
      foreign_keys = { { column = "customer_id", ref_table = "customers", ref_column = "id", constraint = "fk" } },
    }
    local ds = datasource_node().metadata.datasource
    local node = {
      type = "column",
      name = "customer_id",
      level = 3,
      metadata = { datasource = ds, database_name = "shop", table_name = "orders", column_type = "int" },
    }
    local lines
    Tree.describe(node, function(l)
      lines = l
    end)
    assert.are.same(
      { "**orders.customer_id** `int`", "", "Foreign key → customers.id", "", "Table: shop.orders" },
      lines
    )
    assert.are.same({ { op = "constraints", target = { database = "shop", table = "orders" } } }, requests)
  end)

  it("refuses to describe a node outside a table, and reports a failed load", function()
    local err
    Tree.describe(datasource_node(), function(_, e)
      err = e
    end)
    assert.are.equal("K shows the structure of a table or a column", err)
    assert.are.same({}, requests)

    require("abcql.backend").call = function(_, request, callback)
      if request.op == "indexes" then
        callback(nil, "Access denied")
      else
        callback({ result = {} }, nil)
      end
    end
    local meta = { datasource = datasource_node().metadata.datasource, database_name = "shop", table_name = "t" }
    local lines
    Tree.describe({ type = "table", name = "t", level = 2, metadata = meta }, function(l, e)
      lines, err = l, e
    end)
    assert.is_nil(lines)
    assert.are.equal("Error loading indexes: Access denied", err)
  end)

  it("marks a loading node and ignores toggling it again until the load ends", function()
    local pending = {}
    require("abcql.backend").call = function(_, request, callback)
      table.insert(requests, { op = request.op })
      table.insert(pending, callback)
    end
    local redraws = 0
    Tree.set_redraw_fn(function()
      redraws = redraws + 1
    end)
    local node = datasource_node()
    local done = 0
    local function toggle()
      Tree.toggle_node(node, function()
        done = done + 1
      end)
    end

    toggle()
    toggle()
    assert.are.equal(1, #requests)
    assert.are.equal(1, redraws)
    assert.is_true(node.loading)
    local root = { type = "title", name = "Data sources", level = -1, expanded = true, children = { node } }
    assert.are.equal(" loading...", Tree.render(root)[1]:sub(-11))

    pending[1]({ result = { { name = "shop", system = false } } }, nil)
    assert.is_nil(node.loading)
    assert.is_true(node.expanded)
    assert.are.equal(1, done)
    assert.is_nil(Tree.render(root)[1]:find("loading", 1, true))
    Tree.set_redraw_fn(nil)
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

describe("Tree.render", function()
  local Tree

  before_each(function()
    package.loaded["abcql.config"] = nil
    package.loaded["abcql.ui.tree"] = nil
    Tree = require("abcql.ui.tree")
  end)

  local function registry(names)
    local datasources = {}
    for _, name in ipairs(names) do
      datasources[name] = { name = name }
    end
    return {
      get_all_datasources = function()
        return datasources
      end,
    }
  end

  it("starts with the datasources, without a title line", function()
    local root = Tree.build_from_registry(registry({ "prod", "dev" }))
    local lines = Tree.render(root, { active_datasource = "dev" })
    assert.is_not_nil(lines[1]:find("● dev", 1, true))
    assert.is_not_nil(lines[2]:find("○ prod", 1, true))
    assert.is_not_nil(lines[2]:find("prod", 1, true))
    assert.are.equal("dev", Tree.get_node_at_line(1).name)
    assert.are.equal(1, Tree.get_line_of_node(root.children[1]))
  end)

  it("marks a readonly datasource and colors it with its highlight", function()
    require("abcql.config").setup({ ui = { icons = false } })
    local root = Tree.build_from_registry(registry({ "dev", "prod" }))
    root.children[2].metadata.datasource.readonly = true
    root.children[2].metadata.datasource.highlight = "DiagnosticError"
    root.children[2].metadata.datasource.adapter = { ENGINE = "mysql" }
    local lines, highlights = Tree.render(root, { active_datasource = "dev" })
    assert.are.equal("> * dev", lines[1])
    assert.are.equal("> o prod mysql  RO ", lines[2])
    local function groups(line)
      local out = {}
      for _, hl in ipairs(highlights) do
        if hl.line == line then
          table.insert(out, { hl.group, lines[line + 1]:sub(hl.col_start + 1, hl.col_end) })
        end
      end
      return out
    end
    assert.are.same(
      { { "AbcqlTreeIcon", "> *" }, { "AbcqlTreeActive", "> *" }, { "AbcqlTreeActive", "dev" } },
      groups(0)
    )
    assert.are.same({
      { "AbcqlTreeIcon", "> o" },
      { "DiagnosticError", "prod" },
      { "AbcqlTreeMeta", "mysql" },
      { "AbcqlTreeMeta", " " },
      { "AbcqlTreeReadonly", " RO " },
    }, groups(1))
  end)

  it("marks views with their own icon", function()
    require("abcql.config").setup({ ui = { icons = false } })
    local root = Tree.build_from_registry(registry({ "dev" }))
    local ds = root.children[1]
    ds.expanded = true
    ds.children = {
      { type = "table", name = "orders", level = 1, metadata = { table_type = "table" } },
      { type = "table", name = "order_totals", level = 1, metadata = { table_type = "view" } },
    }
    local lines = Tree.render(root)
    assert.are.equal("  > = orders", lines[2])
    assert.are.equal("  > ~ order_totals view", lines[3])
  end)

  it("says (none) under an expanded node without children", function()
    local root = Tree.build_from_registry(registry({ "dev" }))
    local ds = root.children[1]
    ds.expanded = true
    local folder =
      { type = "indexes_folder", name = "Indexes", level = 1, expanded = true, children = {}, metadata = {} }
    ds.children = { folder }
    local lines = Tree.render(root)
    assert.are.equal("    (none)", lines[3])
    assert.is_nil(Tree.get_node_at_line(3))
    assert.are.equal("", lines[4])
  end)

  it("counts what a node has loaded, a table its columns", function()
    require("abcql.config").setup({ ui = { icons = false } })
    local root = Tree.build_from_registry(registry({ "dev" }))
    local ds = root.children[1]
    local column = { type = "column", name = "id", level = 3, metadata = { column_type = "int" } }
    local keys = {
      type = "keys_folder",
      name = "keys & indexes",
      level = 3,
      children = {
        { type = "constraint", name = "PK: id", level = 4, metadata = { constraint_type = "primary_key" } },
        { type = "index", name = "idx (id)", level = 4, metadata = {} },
        { type = "index", name = "idx2 (id)", level = 4, metadata = {} },
      },
      metadata = {},
    }
    local orders = { type = "table", name = "orders", level = 2, children = { column, keys }, metadata = {} }
    local unloaded = { type = "table", name = "users", level = 2, metadata = {} }
    local shop = { type = "database", name = "shop", level = 1, children = { orders, unloaded }, metadata = {} }
    ds.expanded, shop.expanded, orders.expanded = true, true, true
    ds.children = { shop }
    local lines = Tree.render(root)
    assert.are.same({
      "v o dev",
      "  v # shop 2 tables",
      "    v = orders 1",
      "      - id int",
      "      > ! keys & indexes 1 · 2",
      "    > = users",
      "",
    }, lines)
  end)

  it("marks the active database of the active datasource", function()
    require("abcql.config").setup({ ui = { icons = false } })
    local root = Tree.build_from_registry(registry({ "dev", "prod" }))
    local function databases(ds)
      ds.expanded = true
      ds.children = {
        {
          type = "database",
          name = "employees",
          level = 1,
          children = {},
          metadata = { datasource_name = ds.name },
        },
        { type = "database", name = "sys", level = 1, metadata = { datasource_name = ds.name } },
      }
    end
    databases(root.children[1])
    databases(root.children[2])
    local lines, highlights = Tree.render(root, { active_datasource = "dev", active_database = "employees" })
    assert.are.equal("  > # employees ● 0 tables", lines[2])
    assert.are.equal("  > # sys", lines[3])
    -- the same name under another datasource is not active
    assert.are.equal("  > # employees 0 tables", lines[5])
    local groups = {}
    for _, hl in ipairs(highlights) do
      if hl.line == 1 then
        table.insert(groups, { hl.group, lines[2]:sub(hl.col_start + 1, hl.col_end) })
      end
    end
    assert.are.same({
      { "AbcqlTreeIcon", "> #" },
      { "AbcqlTreeActive", "> #" },
      { "AbcqlTreeActive", "employees" },
      { "AbcqlTreeActive", "● " },
      { "AbcqlTreeMeta", "0 tables" },
    }, groups)
    -- not loaded yet: the mark alone
    assert.are.equal("  > # sys ●", Tree.render(root, { active_datasource = "dev", active_database = "sys" })[3])
  end)

  it("right-aligns the metadata to the window width", function()
    require("abcql.config").setup({ ui = { icons = false } })
    local root = Tree.build_from_registry(registry({ "dev" }))
    local ds = root.children[1]
    ds.expanded = true
    ds.children = {
      { type = "column", name = "id", level = 1, metadata = { column_type = "int" } },
      { type = "column", name = "a_long_column_name", level = 1, metadata = { column_type = "varchar" } },
    }
    local lines = Tree.render(root, { width = 20 })
    assert.are.equal("v o dev", lines[1])
    assert.are.equal("  - id          int", lines[2])
    -- too long to align: one space after the name
    assert.are.equal("  - a_long_column_name varchar", lines[3])
  end)

  it("says so when no datasource is configured", function()
    local root = Tree.build_from_registry(registry({}))
    local lines = Tree.render(root)
    assert.are.same({ "No datasources configured", "" }, lines)
    assert.is_nil(Tree.get_node_at_line(1))
  end)
end)
