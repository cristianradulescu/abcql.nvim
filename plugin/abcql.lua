-- plugin/abcql.lua
-- This file is automatically loaded by Neovim when the plugin is installed
-- It defines user commands for the ABCQL plugin

-- Prevent loading the plugin twice
if vim.g.loaded_abcql then
  return
end
vim.g.loaded_abcql = true

-- Create user commands for ABCQL
-- These commands are always available once the plugin is loaded

--- Open the ABCQL UI
--- Creates a two-panel layout with query editor and results (tree hidden by default)
vim.api.nvim_create_user_command("AbcqlUiOpen", function()
  require("abcql.ui").open()
end, {
  desc = "Open ABCQL UI with query editor and results panel",
})

--- Close the ABCQL UI
--- Closes all windows and buffers associated with the ABCQL UI
vim.api.nvim_create_user_command("AbcqlUiClose", function()
  require("abcql.ui").close()
end, {
  desc = "Close ABCQL UI and cleanup all associated windows and buffers",
})

--- Toggle the visibility of the query results panel
--- If visible, hides it; if hidden, shows it in the correct position
vim.api.nvim_create_user_command("AbcqlResultsToggle", function()
  require("abcql.ui").toggle_results()
end, {
  desc = "Toggle visibility of the ABCQL query results panel",
})

--- Toggle the visibility of the data source tree panel
--- If visible, hides it; if hidden, shows it in the correct position
vim.api.nvim_create_user_command("AbcqlTreeToggle", function()
  require("abcql.ui").toggle_tree()
end, {
  desc = "Toggle visibility of the ABCQL data source tree panel",
})

--- Execute the statement under the cursor
vim.api.nvim_create_user_command("AbcqlQueryRun", function()
  require("abcql.db.query").execute_query_at_cursor()
end, {
  desc = "Execute the SQL statement under the cursor",
})

--- Execute the visual selection as one statement
vim.api.nvim_create_user_command("AbcqlQueryRunSelection", function()
  require("abcql.db.query").execute_selection()
end, {
  desc = "Execute the visually selected SQL",
  range = true,
})

--- Execute every statement in the buffer, in order
vim.api.nvim_create_user_command("AbcqlQueryRunBuffer", function()
  require("abcql.db.query").execute_buffer()
end, {
  desc = "Execute all SQL statements in the current buffer sequentially",
})

--- Cancel the running query
vim.api.nvim_create_user_command("AbcqlQueryCancel", function()
  require("abcql.db.query").cancel()
end, {
  desc = "Cancel the running abcql query",
})

--- Commit / roll back the transaction open in the buffer's persistent session
vim.api.nvim_create_user_command("AbcqlTransactionCommit", function()
  require("abcql.db.session").finish_transaction(vim.api.nvim_get_current_buf(), "COMMIT")
end, {
  desc = "COMMIT the transaction of this buffer's persistent session",
})

vim.api.nvim_create_user_command("AbcqlTransactionRollback", function()
  require("abcql.db.session").finish_transaction(vim.api.nvim_get_current_buf(), "ROLLBACK")
end, {
  desc = "ROLLBACK the transaction of this buffer's persistent session",
})

--- Close the buffer's persistent session (asks first when a transaction is open)
vim.api.nvim_create_user_command("AbcqlSessionClose", function()
  require("abcql.db.session").close(vim.api.nvim_get_current_buf(), { can_cancel = true })
end, {
  desc = "Close this buffer's persistent session",
})

--- Attach a datasource to the current buffer (prompts when no name is given)
vim.api.nvim_create_user_command("AbcqlDatasourceAttach", function(opts)
  local name = opts.args ~= "" and opts.args or nil
  require("abcql.db").activate_datasource(vim.api.nvim_get_current_buf(), name)
end, {
  desc = "Attach a datasource to the current buffer",
  nargs = "?",
  complete = function()
    return require("abcql.db").get_datasource_names()
  end,
})

--- Pick a past query from history (re-run, insert or show its result)
vim.api.nvim_create_user_command("AbcqlHistoryPick", function()
  require("abcql.history").pick({ bufnr = vim.api.nvim_get_current_buf() })
end, {
  desc = "Browse query history",
})

--- Export current query results to a file in the given format (asked for when omitted)
--- Saves to current working directory with timestamp
vim.api.nvim_create_user_command("AbcqlExport", function(args)
  require("abcql.export").export_current(args.args)
end, {
  nargs = "?",
  complete = function()
    return require("abcql.export").list_formats()
  end,
  desc = "Export current query results to a file (asked for when omitted)",
})

--- Copy current query results to the clipboard in the given export format
vim.api.nvim_create_user_command("AbcqlExportCopy", function(args)
  local Export = require("abcql.export")
  Export.export_current(args.args, { clipboard = true })
end, {
  nargs = "?",
  complete = function()
    return require("abcql.export").list_formats()
  end,
  desc = "Copy current query results to the clipboard (asked for when omitted)",
})

--- Refresh LSP schema cache for the current buffer's datasource
--- Reloads databases, tables, and columns for SQL completion
vim.api.nvim_create_user_command("AbcqlSchemaRefresh", function()
  local bufnr = vim.api.nvim_get_current_buf()
  local Database = require("abcql.db")
  local datasource = Database.get_active_datasource(bufnr)

  if not datasource then
    vim.notify("No active datasource for this buffer", vim.log.levels.WARN)
    return
  end

  -- The cache lives in the datasource's language server: reload it there, or start one (which loads it).
  -- A failed load is reported by the server's schemaLoaded notification.
  local LSP = require("abcql.lsp")
  if LSP.get_client_id(datasource.name) then
    LSP.refresh_schema(datasource.name, function() end)
  else
    LSP.start(bufnr, datasource, function(err)
      if err then
        vim.notify("abcql: failed to start completion: " .. err, vim.log.levels.ERROR)
      end
    end)
  end
end, {
  desc = "Refresh LSP schema cache for SQL completion",
})

--- Initialize a local .abcql.lua config file in the current working directory
vim.api.nvim_create_user_command("AbcqlConfigInit", function(opts)
  local loader = require("abcql.config.loader")
  local path, err

  if opts.args == "user" then
    path = loader.USER_DATASOURCES_PATH
    local success
    success, err = loader.init_user_config()
    if success then
      vim.notify("Created user config at: " .. path, vim.log.levels.INFO)
      vim.cmd.edit(path)
    end
  else
    path = loader.get_local_config_path()
    local success
    success, err = loader.init_local_config()
    if success then
      vim.notify("Created local config at: " .. path, vim.log.levels.INFO)
      vim.cmd.edit(path)
    end
  end

  if err then
    vim.notify(err, vim.log.levels.WARN)
  end
end, {
  desc = "Initialize abcql config file (.abcql.lua)",
  nargs = "?",
  complete = function()
    return { "local", "user" }
  end,
})

--- Interactively add a datasource to the local or user config file
vim.api.nvim_create_user_command("AbcqlDatasourceAdd", function(opts)
  local scope = opts.args ~= "" and opts.args or nil
  if scope and scope ~= "local" and scope ~= "user" then
    vim.notify("abcql: scope must be 'local' or 'user'", vim.log.levels.WARN)
    return
  end
  require("abcql.config").add_datasource(scope)
end, {
  desc = "Add a datasource to .abcql.lua (local) or the user config",
  nargs = "?",
  complete = function()
    return { "local", "user" }
  end,
})

--- Interactively update a datasource defined in a config file
vim.api.nvim_create_user_command("AbcqlDatasourceUpdate", function(opts)
  local name = opts.args ~= "" and opts.args or nil
  require("abcql.config").update_datasource(name)
end, {
  desc = "Update a datasource in .abcql.lua or the user config",
  nargs = "?",
  complete = function()
    local names = {}
    for _, item in ipairs(require("abcql.config.editor").editable_datasources()) do
      table.insert(names, item.name)
    end
    return names
  end,
})

--- List all configured datasources with their source
vim.api.nvim_create_user_command("AbcqlDatasourceList", function()
  local config = require("abcql.config")
  local loaded = config.get_loaded_datasources()

  if vim.tbl_isempty(loaded) then
    vim.notify("No datasources configured", vim.log.levels.INFO)
    return
  end

  local lines = { "Configured datasources:" }
  local names = vim.tbl_keys(loaded)
  table.sort(names)

  for _, name in ipairs(names) do
    local ds = loaded[name]
    local source_info = ds.source
    if ds.source_path then
      source_info = source_info .. " (" .. ds.source_path .. ")"
    end
    -- Mask the password (the userinfo ends at the last `@` before the host)
    local display_dsn = require("abcql.db.connection.dsn").mask(ds.dsn)
    table.insert(lines, string.format("  %s: %s [%s]", name, display_dsn, source_info))
  end

  vim.notify(table.concat(lines, "\n"), vim.log.levels.INFO)
end, {
  desc = "List all configured datasources",
})

--- Reload datasources from config files
vim.api.nvim_create_user_command("AbcqlDatasourceReload", function()
  require("abcql.config").reload_datasources()
end, {
  desc = "Reload datasources from config files",
})

--- Navigate to previous query in history
vim.api.nvim_create_user_command("AbcqlHistoryBack", function()
  require("abcql.ui").history_back()
end, {
  desc = "Navigate to previous query in history",
})

--- Navigate to next query in history (toward latest)
vim.api.nvim_create_user_command("AbcqlHistoryForward", function()
  require("abcql.ui").history_forward()
end, {
  desc = "Navigate to next query in history",
})

--- Clear all query history
vim.api.nvim_create_user_command("AbcqlHistoryClear", function()
  local History = require("abcql.history")
  local deleted = History.clear()
  vim.notify(string.format("Cleared %d history entries", deleted), vim.log.levels.INFO)
end, {
  desc = "Clear all query history",
})

--- Empty the Output tab's query log (history is kept)
vim.api.nvim_create_user_command("AbcqlOutputClear", function()
  require("abcql.ui.output_log").clear()
end, {
  desc = "Empty the Output tab's query log",
})

--- Show query history info
vim.api.nvim_create_user_command("AbcqlHistoryInfo", function()
  local History = require("abcql.history")
  local count = History.count()
  local pos, total = History.get_position()

  if count == 0 then
    vim.notify("No query history", vim.log.levels.INFO)
  else
    local status = pos == 0 and "viewing latest" or string.format("viewing %d/%d", pos, total)
    vim.notify(string.format("Query history: %d entries (%s)", count, status), vim.log.levels.INFO)
  end
end, {
  desc = "Show query history information",
})
