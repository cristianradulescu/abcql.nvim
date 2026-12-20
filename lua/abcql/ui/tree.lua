---@class TreeNode
---@field type "title"|"datasource"|"database"|"table"|"column"|"keys_folder"|"constraints_folder"|"constraint"|"indexes_folder"|"index"
---@field name string Display name of the node
---@field level number Indentation level (0 for datasource, 1 for database, etc.)
---@field expanded boolean Whether the node is currently expanded
---@field children TreeNode[]|nil Child nodes (nil until first expansion)
---@field loading boolean|nil Set while its children are being fetched
---@field metadata table Additional context (datasource, database_name, table_name, column_type, constraint_type, etc.)

---@class abcql.ui.Tree
local Tree = {}

local state = {
  root = nil,
  line_to_node = {},
  --- @type fun(results: any, title: string?, opts: table?)|nil Display callback set by UI module
  display_fn = nil,
  --- @type fun()|nil Redraws the tree window, set by UI module
  redraw_fn = nil,
}

local NS = vim.api.nvim_create_namespace("abcql_tree")

--- Set the display callback used by browse_table_data
--- This breaks the circular dependency between tree and UI modules
--- @param fn fun(results: any, title: string?, opts: table?)
function Tree.set_display_fn(fn)
  state.display_fn = fn
end

--- Set the callback that redraws the tree window (used to show a node's loading mark)
--- @param fn fun()
function Tree.set_redraw_fn(fn)
  state.redraw_fn = fn
end

--- Drop the cached tree so the next render rebuilds it from the registry
function Tree.reset()
  state.root = nil
  state.line_to_node = {}
end

local NERD_ICONS = {
  expanded = "󰅀",
  collapsed = "󰅂",
  leaf = "•",
  datasource = "○",
  active_datasource = "●",
  database = "󰆼",
  table = "󰓫",
  view = "󰈈",
  column = "󰠵",
  constraints = "󰌆",
  primary_key = "󰌆",
  foreign_key = "󰿡",
  indexes = "󰗅",
  index = "󰗅",
  keys = "󰌆",
}

local ASCII_ICONS = {
  expanded = "v",
  collapsed = ">",
  leaf = "-",
  datasource = "o",
  active_datasource = "*",
  database = "#",
  table = "=",
  view = "~",
  column = "-",
  constraints = "!",
  primary_key = "PK",
  foreign_key = "FK",
  indexes = "*",
  index = "*",
  keys = "!",
}

--- Icon set according to `ui.icons`
--- @return table<string, string>
local function icons()
  local ok, config = pcall(require, "abcql.config")
  if ok and type(config.ui) == "table" and config.ui.icons == false then
    return ASCII_ICONS
  end
  return NERD_ICONS
end

--- Create a new tree node
--- @param type "title"|"datasource"|"database"|"table"|"column"|"keys_folder"|"constraints_folder"|"constraint"|"indexes_folder"|"index" Node type
--- @param name string Display name
--- @param level number Indentation level (0 = datasource, 1 = database, 2 = table, 3 = column)
--- @param metadata table Additional node context
--- @return TreeNode
local function create_node(type, name, level, metadata)
  return {
    type = type,
    name = name,
    level = level,
    expanded = false,
    children = nil,
    metadata = metadata or {},
  }
end

--- Build the initial tree structure from the connection registry
--- Creates a root node with all registered datasources as children
--- @param registry abcql.db.connection.Registry Connection registry containing datasources
--- @return TreeNode Root node of the tree
function Tree.build_from_registry(registry)
  local root = create_node("title", "Data sources", -1, {})
  root.children = {}
  root.expanded = true

  local datasources = registry:get_all_datasources()
  for name, datasource in pairs(datasources) do
    local ds_node = create_node("datasource", name, 0, {
      datasource_name = name,
      datasource = datasource,
    })
    table.insert(root.children, ds_node)
  end

  table.sort(root.children, function(a, b)
    return a.name < b.name
  end)

  state.root = root
  return root
end

--- Calculate indentation string for a given tree level
--- @param level number Tree level (-1 for root, 0+ for children)
--- @return string Indentation string (2 spaces per level)
local function get_indent(level)
  if level < 0 then
    return ""
  end
  return string.rep("  ", level)
end

--- How many children a node has loaded (a table counts its columns, not its folders); nil
--- until they are loaded, so counting never fetches anything
--- @param node TreeNode
--- @return number|nil
local function loaded_count(node)
  if not node.children or not Tree.is_expandable(node) then
    return nil
  end
  if node.type ~= "table" then
    return #node.children
  end
  local columns = 0
  for _, child in ipairs(node.children) do
    if child.type == "column" then
      columns = columns + 1
    end
  end
  return columns
end

--- Whether a node is the database the editor buffer's queries run in
--- @param node TreeNode
--- @param active { datasource: string?, database: string? }
--- @return boolean
local function is_active_database(node, active)
  return node.type == "database"
    and active.database ~= nil
    and node.metadata.datasource_name == active.datasource
    and node.name == active.database
end

--- The right-aligned metadata of a node: segments of text and highlight group
--- @param node TreeNode
--- @param active_db boolean The node is the active database (● in front of its count)
--- @return { [1]: string, [2]: string }[]
local function node_meta(node, active_db)
  if node.loading then
    return { { "loading...", "AbcqlTreeMeta" } }
  end
  if active_db then
    local meta = node_meta(node, false)
    table.insert(meta, 1, { #meta > 0 and "● " or "●", "AbcqlTreeActive" })
    return meta
  end
  local count = loaded_count(node)
  if node.type == "datasource" then
    local datasource = node.metadata.datasource or {}
    local meta = {}
    local engine = datasource.adapter and datasource.adapter.ENGINE
    if engine then
      table.insert(meta, { engine, "AbcqlTreeMeta" })
    end
    if datasource.readonly then
      if #meta > 0 then
        table.insert(meta, { " ", "AbcqlTreeMeta" })
      end
      table.insert(meta, { " RO ", "AbcqlTreeReadonly" })
    end
    return meta
  elseif node.type == "database" and count then
    return { { count == 1 and "1 table" or (count .. " tables"), "AbcqlTreeMeta" } }
  elseif node.type == "table" and node.metadata.table_type == "view" then
    return { { "view", "AbcqlTreeMeta" } }
  elseif node.type == "column" and node.metadata.column_type then
    return { { node.metadata.column_type, "AbcqlTreeMeta" } }
  elseif node.type == "keys_folder" and node.children then
    local keys, indexes = 0, 0
    for _, child in ipairs(node.children) do
      if child.type == "index" then
        indexes = indexes + 1
      else
        keys = keys + 1
      end
    end
    return { { keys .. " · " .. indexes, "AbcqlTreeMeta" } }
  elseif count then
    return { { tostring(count), "AbcqlTreeMeta" } }
  end
  return {}
end

--- Format a tree node into a display line: indentation, icon and name on the left, the node's
--- metadata (counts, types, engine, badges) right-aligned to `width`
--- @param node TreeNode Node to format
--- @param active { datasource: string?, database: string? } The editor buffer's datasource and the database its queries run in
--- @param width number|nil Text width of the window (nil: the metadata follows the name)
--- @return string line Formatted display line
--- @return { group: string, col_start: number, col_end: number }[] highlights Byte ranges to highlight
local function format_node_line(node, active, width)
  local ICONS = icons()
  local indent = get_indent(node.level)
  local icon

  if node.type == "column" then
    icon = ICONS.column
  elseif node.type == "constraint" then
    if node.metadata.constraint_type == "primary_key" then
      icon = ICONS.primary_key
    else
      icon = ICONS.foreign_key
    end
  elseif node.type == "index" then
    icon = ICONS.index
  elseif node.expanded then
    icon = ICONS.expanded
  else
    icon = ICONS.collapsed
  end

  local active_db = is_active_database(node, active)
  active = (node.type == "datasource" and active.datasource == node.name) or active_db
  if node.type == "datasource" then
    icon = icon .. " " .. (active and ICONS.active_datasource or ICONS.datasource)
  elseif node.type == "database" then
    icon = icon .. " " .. ICONS.database
  elseif node.type == "table" then
    icon = icon .. " " .. (node.metadata.table_type == "view" and ICONS.view or ICONS.table)
  elseif node.type == "keys_folder" then
    icon = icon .. " " .. ICONS.keys
  elseif node.type == "constraints_folder" then
    icon = icon .. " " .. ICONS.constraints
  elseif node.type == "indexes_folder" then
    icon = icon .. " " .. ICONS.indexes
  end

  local highlights = {}
  local prefix = indent .. icon .. " "
  table.insert(highlights, { group = "AbcqlTreeIcon", col_start = #indent, col_end = #indent + #icon })
  local line = prefix .. node.name
  local name_group
  if node.type == "datasource" then
    -- Same marks as the editor's winbar: the datasource's own color; ● marks the active one
    local datasource = node.metadata.datasource or {}
    name_group = datasource.highlight or (active and "AbcqlTreeActive") or nil
    if active then
      table.insert(highlights, { group = "AbcqlTreeActive", col_start = #indent, col_end = #indent + #icon })
    end
  elseif active_db then
    -- The database the queries run in: the DSN's, or the one a session's USE moved to
    name_group = "AbcqlTreeActive"
    table.insert(highlights, { group = "AbcqlTreeActive", col_start = #indent, col_end = #indent + #icon })
  elseif node.type == "keys_folder" then
    name_group = "AbcqlTreeType"
  end
  if name_group then
    table.insert(highlights, { group = name_group, col_start = #prefix, col_end = #line })
  end

  local meta = node_meta(node, active_db)
  if #meta > 0 then
    local meta_width = 0
    for _, seg in ipairs(meta) do
      meta_width = meta_width + vim.fn.strdisplaywidth(seg[1])
    end
    -- One space at least; right-aligned with a one-column margin when the window is wide enough
    local gap = 1
    if width then
      gap = math.max(1, width - 1 - vim.fn.strdisplaywidth(line) - meta_width)
    end
    line = line .. string.rep(" ", gap)
    for _, seg in ipairs(meta) do
      table.insert(highlights, { group = seg[2], col_start = #line, col_end = #line + #seg[1] })
      line = line .. seg[1]
    end
  end

  return line, highlights
end

--- Render the tree into display lines and build line-to-node mapping
--- Only expanded nodes and their visible children are included in the output; the root
--- itself has no line, its datasources start at the first one.
--- @param root TreeNode Root node to render
--- @param opts? { active_datasource: string?, active_database: string?, width: number? } active_database: the database the editor buffer's queries run in (under active_datasource); width: text width the metadata is right-aligned to
--- @return string[] lines Array of formatted display lines
--- @return table[] highlights Array of { line (0-indexed), group, col_start, col_end }
function Tree.render(root, opts)
  opts = opts or {}
  state.line_to_node = {}
  local lines = {}
  local highlights = {}
  local line_num = 1

  local function render_node(node)
    if not node then
      return
    end

    local active = { datasource = opts.active_datasource, database = opts.active_database }
    local line, line_highlights = format_node_line(node, active, opts.width)
    table.insert(lines, line)
    for _, hl in ipairs(line_highlights) do
      hl.line = line_num - 1
      table.insert(highlights, hl)
    end
    state.line_to_node[line_num] = node
    line_num = line_num + 1

    if node.expanded and node.children then
      for _, child in ipairs(node.children) do
        render_node(child)
      end
      -- An empty folder (no keys, no indexes, no tables) says so rather than looking unloaded
      if #node.children == 0 then
        local empty = get_indent(node.level + 1) .. "(none)"
        table.insert(lines, empty)
        table.insert(highlights, { line = line_num - 1, group = "AbcqlTreeType", col_start = 0, col_end = #empty })
        line_num = line_num + 1
      end
    end
  end

  -- The root only groups the datasources: the window's winbar already names the panel
  for _, child in ipairs(root and root.children or {}) do
    render_node(child)
  end
  if #lines == 0 then
    table.insert(lines, "No datasources configured")
    table.insert(highlights, { line = 0, group = "Comment", col_start = 0, col_end = #lines[1] })
  end
  table.insert(lines, "")

  return lines, highlights
end

--- Apply highlights produced by Tree.render to the tree buffer
--- @param buf number
--- @param highlights table[]
function Tree.apply_highlights(buf, highlights)
  vim.api.nvim_buf_clear_namespace(buf, NS, 0, -1)
  for _, hl in ipairs(highlights or {}) do
    pcall(vim.api.nvim_buf_set_extmark, buf, NS, hl.line, hl.col_start, {
      end_col = hl.col_end,
      hl_group = hl.group,
    })
  end
end

--- Get the tree node at a specific buffer line number
--- @param line_num number Buffer line number (1-indexed)
--- @return TreeNode|nil Node at the line, or nil if no node exists
function Tree.get_node_at_line(line_num)
  return state.line_to_node[line_num]
end

--- Get the buffer line of a node from the last render
--- @param node TreeNode
--- @return number|nil line 1-indexed line number
function Tree.get_line_of_node(node)
  for line, n in pairs(state.line_to_node) do
    if n == node then
      return line
    end
  end
  return nil
end

--- Fully qualified, escaped name for a database/table/column node, as the backend returned it
--- (`db`, `db`.`table`, `table`.`column`, quoted for the engine)
--- @param node TreeNode
--- @return string|nil
function Tree.qualified_name(node)
  if node.type == "database" or node.type == "table" or node.type == "column" then
    return node.metadata.qualified or node.name
  end
  return nil
end

--- Whether a node can be expanded (has, or can load, children)
--- @param node TreeNode
--- @return boolean
function Tree.is_expandable(node)
  return node.type ~= "column" and node.type ~= "constraint" and node.type ~= "index"
end

--- The node whose children hold this one; nil for a datasource (its parent, the root, has no line)
--- @param node TreeNode
--- @return TreeNode|nil
function Tree.parent_of(node)
  local function find(current)
    for _, child in ipairs(current.children or {}) do
      if child == node then
        return current
      end
      local found = find(child)
      if found then
        return found
      end
    end
    return nil
  end
  local parent = state.root and find(state.root)
  if parent == state.root then
    return nil
  end
  return parent
end

--- Reload a node's children from the database (drops the cached subtree)
--- @param node TreeNode
--- @param callback function|nil Called after the reload completes
function Tree.reload_node(node, callback)
  if node.type == "title" then
    Tree.reset()
    if callback then
      callback()
    end
    return
  end
  if not Tree.is_expandable(node) then
    return
  end
  node.children = nil
  node.expanded = false
  Tree.toggle_node(node, callback)
end

--- Expand a datasource node (loading it if needed) and the database its DSN
--- points at, so the tree opens on what the editor is connected to.
--- @param datasource_name string
--- @param callback function|nil Called after each expansion step
function Tree.expand_datasource(datasource_name, callback)
  local root = state.root
  if not root or not root.children then
    return
  end
  for _, ds_node in ipairs(root.children) do
    if ds_node.type == "datasource" and ds_node.name == datasource_name then
      local function expand_database()
        if callback then
          callback()
        end
        local datasource = ds_node.metadata.datasource
        local db_name = datasource and datasource.adapter and datasource.adapter.config.database
        if not db_name or not ds_node.children then
          return
        end
        for _, db_node in ipairs(ds_node.children) do
          if db_node.name == db_name and not db_node.expanded then
            Tree.toggle_node(db_node, callback)
            return
          end
        end
      end
      if ds_node.expanded then
        expand_database()
      else
        Tree.toggle_node(ds_node, expand_database)
      end
      return
    end
  end
end

--- Collect all loaded table nodes (depth-first)
--- @return TreeNode[]
local function loaded_tables()
  local tables = {}
  local function walk(node)
    if node.type == "table" then
      table.insert(tables, node)
    end
    for _, child in ipairs(node.children or {}) do
      walk(child)
    end
  end
  if state.root then
    walk(state.root)
  end
  return tables
end

--- Pick a loaded table with vim.ui.select, expand its ancestors and hand it to the callback
--- @param callback fun(node: TreeNode)
function Tree.filter(callback)
  local tables = loaded_tables()
  if #tables == 0 then
    vim.notify("abcql: expand a database first to filter its tables", vim.log.levels.INFO)
    return
  end

  vim.ui.select(tables, {
    prompt = "Jump to table:",
    format_item = function(node)
      return node.metadata.datasource_name .. " / " .. node.metadata.database_name .. " / " .. node.name
    end,
  }, function(node)
    if not node then
      return
    end
    -- Make sure the node's ancestors are expanded so it can be rendered
    local function expand_path(current)
      if current == node then
        return true
      end
      for _, child in ipairs(current.children or {}) do
        if expand_path(child) then
          current.expanded = true
          return true
        end
      end
      return false
    end
    if state.root then
      expand_path(state.root)
    end
    callback(node)
  end)
end

--- Toggle a node's expanded state or lazy-load its children
--- Behavior:
--- - Columns, constraints, and indexes cannot be expanded (no-op)
--- - If expanded: collapse the node
--- - If collapsed with children already loaded: expand the node
--- - If collapsed without children: trigger async load (the node shows "loading..." until it
---   ends; toggling it again meanwhile is ignored), then expand on success
--- @param node TreeNode Node to toggle
--- @param callback function|nil Called after toggle completes (for UI refresh)
function Tree.toggle_node(node, callback)
  if not Tree.is_expandable(node) then
    return
  end

  if node.expanded then
    node.expanded = false
    if callback then
      callback()
    end
    return
  end

  if node.children then
    node.expanded = true
    if callback then
      callback()
    end
    return
  end

  local load = ({
    datasource = Tree.load_databases,
    database = Tree.load_tables,
    table = Tree.load_columns,
    keys_folder = Tree.load_keys,
    constraints_folder = Tree.load_constraints,
    indexes_folder = Tree.load_indexes,
  })[node.type]
  -- A node already loading ignores the repeated key: one fetch, one expansion
  if not load or node.loading then
    return
  end

  node.loading = true
  if state.redraw_fn then
    state.redraw_fn()
  end
  load(node, function(success)
    node.loading = nil
    if success then
      node.expanded = true
    end
    if callback then
      callback()
    end
  end)
end

--- Asynchronously load databases for a datasource node
--- Creates child nodes for each database and stores them sorted alphabetically
--- @param datasource_node TreeNode Datasource node to load children for
--- @param callback fun(success: boolean) Called with true on success, false on error
function Tree.load_databases(datasource_node, callback)
  local datasource = datasource_node.metadata.datasource
  if not datasource or not datasource.adapter then
    vim.notify("No adapter for datasource: " .. datasource_node.name, vim.log.levels.ERROR)
    callback(false)
    return
  end

  datasource.adapter:schema("databases", nil, function(databases, err)
    if err then
      vim.notify("Error loading databases: " .. err, vim.log.levels.ERROR)
      callback(false)
      return
    end

    datasource_node.children = {}
    for _, db in ipairs(databases or {}) do
      local db_node = create_node("database", db.name, datasource_node.level + 1, {
        datasource_name = datasource_node.name,
        datasource = datasource,
        database_name = db.name,
        system = db.system == true,
        qualified = db.qualified,
      })
      table.insert(datasource_node.children, db_node)
    end

    -- system schemas (information_schema, ...) go after the user's own databases
    table.sort(datasource_node.children, function(a, b)
      local sa, sb = a.metadata.system, b.metadata.system
      if sa ~= sb then
        return sb
      end
      return a.name < b.name
    end)

    callback(true)
  end)
end

--- Asynchronously load tables for a database node
--- Creates child nodes for each table and stores them sorted alphabetically
--- @param database_node TreeNode Database node to load children for
--- @param callback fun(success: boolean) Called with true on success, false on error
function Tree.load_tables(database_node, callback)
  local datasource = database_node.metadata.datasource
  local database_name = database_node.metadata.database_name

  if not datasource or not datasource.adapter then
    vim.notify("No adapter for database: " .. database_node.name, vim.log.levels.ERROR)
    callback(false)
    return
  end

  datasource.adapter:schema("tables", { database = database_name }, function(tables, err)
    if err then
      vim.notify("Error loading tables: " .. err, vim.log.levels.ERROR)
      callback(false)
      return
    end

    database_node.children = {}
    for _, tbl in ipairs(tables or {}) do
      local table_node = create_node("table", tbl.name, database_node.level + 1, {
        datasource_name = database_node.metadata.datasource_name,
        datasource = datasource,
        database_name = database_name,
        table_name = tbl.name,
        table_type = tbl.type,
        qualified = tbl.qualified,
      })
      table.insert(database_node.children, table_node)
    end

    table.sort(database_node.children, function(a, b)
      return a.name < b.name
    end)

    callback(true)
  end)
end

--- Asynchronously load columns for a table node
--- Creates child nodes for each column with type information
--- Also adds a Constraints folder node at the end
--- @param table_node TreeNode Table node to load children for
--- @param callback fun(success: boolean) Called with true on success, false on error
function Tree.load_columns(table_node, callback)
  local datasource = table_node.metadata.datasource
  local database_name = table_node.metadata.database_name
  local table_name = table_node.metadata.table_name

  if not datasource or not datasource.adapter then
    vim.notify("No adapter for table: " .. table_node.name, vim.log.levels.ERROR)
    callback(false)
    return
  end

  local target = { database = database_name, table = table_name }
  datasource.adapter:schema("columns", target, function(columns, err)
    if err then
      vim.notify("Error loading columns: " .. err, vim.log.levels.ERROR)
      callback(false)
      return
    end

    table_node.children = {}
    for _, column in ipairs(columns or {}) do
      local col_node = create_node("column", column.name, table_node.level + 1, {
        datasource_name = table_node.metadata.datasource_name,
        datasource = datasource,
        database_name = database_name,
        table_name = table_name,
        column_type = column.type,
        qualified = column.qualified,
      })
      table.insert(table_node.children, col_node)
    end

    -- Keys (primary, foreign) and indexes, under one folder after the columns
    local keys_node = create_node("keys_folder", "keys & indexes", table_node.level + 1, {
      datasource_name = table_node.metadata.datasource_name,
      datasource = datasource,
      database_name = database_name,
      table_name = table_name,
    })
    table.insert(table_node.children, keys_node)

    callback(true)
  end)
end

--- Asynchronously load a "keys & indexes" folder: the table's primary and foreign keys, then
--- its indexes
--- @param keys_node TreeNode
--- @param callback fun(success: boolean)
function Tree.load_keys(keys_node, callback)
  local constraints = { level = keys_node.level, metadata = keys_node.metadata }
  local indexes = { level = keys_node.level, metadata = keys_node.metadata }
  Tree.load_constraints(constraints, function(ok)
    if not ok then
      callback(false)
      return
    end
    Tree.load_indexes(indexes, function(ok_indexes)
      if not ok_indexes then
        callback(false)
        return
      end
      keys_node.children = vim.list_extend(constraints.children or {}, indexes.children or {})
      callback(true)
    end)
  end)
end

--- Asynchronously load constraints for a constraints folder node
--- Creates child nodes for primary key and foreign key constraints
--- @param constraints_node TreeNode Constraints folder node to load children for
--- @param callback fun(success: boolean) Called with true on success, false on error
function Tree.load_constraints(constraints_node, callback)
  local datasource = constraints_node.metadata.datasource
  local database_name = constraints_node.metadata.database_name
  local table_name = constraints_node.metadata.table_name

  if not datasource or not datasource.adapter then
    vim.notify("No adapter for constraints: " .. constraints_node.name, vim.log.levels.ERROR)
    callback(false)
    return
  end

  local target = { database = database_name, table = table_name }
  datasource.adapter:schema("constraints", target, function(constraints, err)
    if err then
      vim.notify("Error loading constraints: " .. err, vim.log.levels.ERROR)
      callback(false)
      return
    end

    constraints_node.children = {}
    constraints = constraints or {}

    -- Add primary key node if exists
    if constraints.primary_key and #constraints.primary_key > 0 then
      local pk_text = "PK: " .. table.concat(constraints.primary_key, ", ")
      local pk_node = create_node("constraint", pk_text, constraints_node.level + 1, {
        constraint_type = "primary_key",
        datasource = datasource,
        database_name = database_name,
        table_name = table_name,
      })
      table.insert(constraints_node.children, pk_node)
    end

    -- Add foreign key nodes
    for _, fk in ipairs(constraints.foreign_keys or {}) do
      local fk_text = string.format("FK: %s → %s.%s", fk.column, fk.ref_table, fk.ref_column)
      local fk_node = create_node("constraint", fk_text, constraints_node.level + 1, {
        constraint_type = "foreign_key",
        datasource = datasource,
        database_name = database_name,
        table_name = table_name,
      })
      table.insert(constraints_node.children, fk_node)
    end

    callback(true)
  end)
end

--- Asynchronously load indexes for an indexes folder node
--- Creates child nodes for each index with column information
--- @param indexes_node TreeNode Indexes folder node to load children for
--- @param callback fun(success: boolean) Called with true on success, false on error
function Tree.load_indexes(indexes_node, callback)
  local datasource = indexes_node.metadata.datasource
  local database_name = indexes_node.metadata.database_name
  local table_name = indexes_node.metadata.table_name

  if not datasource or not datasource.adapter then
    vim.notify("No adapter for indexes: " .. indexes_node.name, vim.log.levels.ERROR)
    callback(false)
    return
  end

  local target = { database = database_name, table = table_name }
  datasource.adapter:schema("indexes", target, function(indexes, err)
    if err then
      vim.notify("Error loading indexes: " .. err, vim.log.levels.ERROR)
      callback(false)
      return
    end

    indexes_node.children = {}

    for _, idx in ipairs(indexes or {}) do
      local unique_marker = idx.unique and "UNIQUE " or ""
      local idx_text = string.format("%s%s (%s)", unique_marker, idx.name, table.concat(idx.columns, ", "))
      local idx_node = create_node("index", idx_text, indexes_node.level + 1, {
        index_name = idx.name,
        unique = idx.unique,
        datasource = datasource,
        database_name = database_name,
        table_name = table_name,
      })
      table.insert(indexes_node.children, idx_node)
    end

    callback(true)
  end)
end

--- Markdown describing a table, laid out like the language server's hover on a table name
--- (one row per column with its PK/FK marks), followed by the table's indexes
--- @param database string
--- @param table_name string
--- @param columns { name: string, type: string }[]
--- @param constraints { primary_key: string[]?, foreign_keys: table[]? }|nil
--- @param indexes { name: string, columns: string[], unique: boolean }[]|nil
--- @return string[]
function Tree.table_markdown(database, table_name, columns, constraints, indexes)
  local pk, fks = {}, {}
  for _, c in ipairs((constraints or {}).primary_key or {}) do
    pk[c] = true
  end
  for _, fk in ipairs((constraints or {}).foreign_keys or {}) do
    fks[fk.column] = fk
  end

  local lines = {
    string.format("**%s.%s** (table, %d columns)", database, table_name, #columns),
    "",
    "| column | type | |",
    "|---|---|---|",
  }
  for _, c in ipairs(columns) do
    local marks = {}
    if pk[c.name] then
      table.insert(marks, "PK")
    end
    local fk = fks[c.name]
    if fk then
      table.insert(marks, "FK → " .. fk.ref_table .. "." .. fk.ref_column)
    end
    table.insert(lines, string.format("| `%s` | %s | %s |", c.name, c.type or "", table.concat(marks, ", ")))
  end

  if indexes and #indexes > 0 then
    vim.list_extend(lines, { "", "**Indexes**", "" })
    for _, idx in ipairs(indexes) do
      local unique = idx.unique and " unique" or ""
      table.insert(lines, string.format("- `%s` (%s)%s", idx.name, table.concat(idx.columns or {}, ", "), unique))
    end
  end
  return lines
end

--- Markdown describing a column, laid out like the language server's hover on a column name
--- @param database string
--- @param table_name string
--- @param column { name: string, type: string }
--- @param constraints { primary_key: string[]?, foreign_keys: table[]? }|nil
--- @return string[]
function Tree.column_markdown(database, table_name, column, constraints)
  local lines = { string.format("**%s.%s** `%s`", table_name, column.name, column.type or "") }
  for _, c in ipairs((constraints or {}).primary_key or {}) do
    if c == column.name then
      vim.list_extend(lines, { "", "Primary key" })
    end
  end
  for _, fk in ipairs((constraints or {}).foreign_keys or {}) do
    if fk.column == column.name then
      vim.list_extend(lines, { "", string.format("Foreign key → %s.%s", fk.ref_table, fk.ref_column) })
    end
  end
  vim.list_extend(lines, { "", string.format("Table: %s.%s", database, table_name) })
  return lines
end

--- Describe the structure of the table (or column) a node belongs to, as markdown lines.
--- A table node, or any node under one but a column (key, index, their folders), describes the table: its columns
--- with their keys, then its indexes. A column node describes the column. Fetched from the
--- database each time, so it is current even when the node's children were loaded earlier.
--- @param node TreeNode
--- @param callback fun(lines: string[]|nil, err: string|nil)
function Tree.describe(node, callback)
  local meta = node.metadata or {}
  local datasource = meta.datasource
  if not meta.table_name or not datasource then
    callback(nil, "K shows the structure of a table or a column")
    return
  end
  if not datasource.adapter then
    callback(nil, "No adapter for table: " .. meta.table_name)
    return
  end

  local target = { database = meta.database_name, table = meta.table_name }
  local ops = node.type == "column" and { "constraints" } or { "columns", "constraints", "indexes" }
  local answers, failed, pending = {}, nil, #ops
  local function done()
    pending = pending - 1
    if pending > 0 then
      return
    end
    if failed then
      callback(nil, failed)
    elseif node.type == "column" then
      local column = { name = node.name, type = meta.column_type }
      callback(Tree.column_markdown(meta.database_name, meta.table_name, column, answers.constraints), nil)
    else
      local lines = Tree.table_markdown(
        meta.database_name,
        meta.table_name,
        answers.columns or {},
        answers.constraints,
        answers.indexes
      )
      callback(lines, nil)
    end
  end
  for _, op in ipairs(ops) do
    datasource.adapter:schema(op, target, function(result, err)
      if err then
        failed = failed or ("Error loading " .. op .. ": " .. err)
      else
        answers[op] = result
      end
      done()
    end)
  end
end

--- Get the current tree root node
--- @return TreeNode|nil Root node, or nil if tree hasn't been built yet
function Tree.get_root()
  return state.root
end

--- Browse table data by executing a SELECT query
--- Only works when called on a table node
--- @param node TreeNode Table node to browse
--- @param callback fun(success: boolean) Called after query execution
function Tree.browse_table_data(node, callback)
  if node.type ~= "table" then
    vim.notify("Can only browse data for table nodes", vim.log.levels.WARN)
    if callback then
      callback(false)
    end
    return
  end

  local datasource = node.metadata.datasource
  local database_name = node.metadata.database_name
  local table_name = node.metadata.table_name

  if not datasource or not datasource.adapter then
    vim.notify("No adapter for table: " .. node.name, vim.log.levels.ERROR)
    if callback then
      callback(false)
    end
    return
  end

  -- SELECT from the qualified, escaped name the backend gave the table node
  local query = "SELECT * FROM " .. (node.metadata.qualified or (database_name .. "." .. table_name))

  local Query = require("abcql.db.query")
  local History = require("abcql.history")

  -- Same rule as Query.run: the configured auto-LIMIT bounds the result and
  -- max_rows is lifted; with auto-LIMIT disabled max_rows caps it instead.
  local opts = { database = database_name }
  local limit = require("abcql.db.limit").for_datasource(datasource)
  if limit > 0 then
    query = string.format("%s LIMIT %d", query, limit)
    opts.max_rows = 0
  end

  Query.execute_async(datasource.adapter, query, function(results, err)
    -- Save to history (both success and error cases)
    local _, history_id = History.save(query, datasource.name, database_name, results, err)
    require("abcql.ui.output_log").add({ datasource = datasource, statements = { { sql = query } } }, {
      results = results and { results } or nil,
      history_ids = { history_id },
      err = err,
      error_history_id = history_id,
    })

    local display_opts = { query = query, datasource = datasource, history_id = history_id }
    if err then
      if state.display_fn then
        state.display_fn(err, nil, display_opts)
      end
      if callback then
        callback(false)
      end
      return
    end

    if state.display_fn then
      state.display_fn(results, nil, display_opts)
    end

    if callback then
      callback(true)
    end
  end, opts)
end

return Tree
