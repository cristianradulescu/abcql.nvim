vim.opt.runtimepath:append(".")

require("abcql").setup({
  datasources = {
    test = "mysql://dbuser:dbpassword@localhost:33060/employees",
  },
})

-- Mock vim.ui.select for headless testing to prevent it from hanging
local original_vim_ui_select = vim.ui.select
vim.ui.select = function(items, opts, on_choice)
  -- Simulate selecting the 'test' data source, which is configured above
  on_choice("test")
end

print("=== Testing MySQLAdapter:execute_query() ===\n")

local current_buf = vim.api.nvim_get_current_buf()
-- Named like a file so the language server's textDocument URIs resolve to it
vim.api.nvim_buf_set_name(current_buf, vim.fn.tempname() .. ".sql")
vim.api.nvim_buf_set_lines(current_buf, 0, -1, false, { "SELECT  FROM employees e;", "SELECT * FROM no_such_table;" })
local db = require("abcql.db")
db.activate_datasource(current_buf)
print("✓ Activated data source for current buffer")
local active_datasource = db.connectionRegistry:get_datasource(db.get_active_datasource(current_buf).name)
print("✓ Active datasource: " .. (active_datasource.name or "nil"))

local adapter = active_datasource.adapter
print("✓ Got adapter: " .. type(adapter))
print("✓ Adapter engine: " .. (adapter.ENGINE or "unknown"))
print()

-- Test 1: Async query with callback
print("--- Test 1: Async Query (with callback) ---")
adapter:execute_query("SHOW DATABASES", nil, function(results, err_test1)
  if err_test1 then
    print("❌ Async query failed: " .. err_test1)
  else
    print("✓ Async query succeeded!")
    print("Results type: " .. type(results))
    print("Results: " .. vim.inspect(results))
  end
  print()
end)

-- Test 2: Sync query (no callback)
print("--- Test 2: Sync Query (no callback) ---")
local sync_results, sync_err =
  adapter:execute_query("SELECT last_name FROM employees LIMIT 3", { skip_column_names = false })
if sync_err then
  print("❌ Sync query failed: " .. sync_err)
else
  print("✓ Sync query succeeded!")
  print("Results: " .. vim.inspect(sync_results))
end
print()

-- Test 3: Query with options
print("--- Test 3: Query with skip_column_names option ---")
adapter:execute_query(
  "SELECT 'hello' as greeting, 123 as number",
  { skip_column_names = true },
  function(results, err_test3)
    if err_test3 then
      print("❌ Query failed: " .. err_test3)
    else
      print("✓ Query succeeded!")
      print("Results: " .. vim.inspect(results))
    end
    print()
  end
)

-- Test 4: the language server (abcql-backend lsp) against the employees schema
print("--- Test 4: Language server ---")
local lsp_failures = 0
local function check(ok, what)
  print((ok and "✓ " or "❌ ") .. what)
  if not ok then
    lsp_failures = lsp_failures + 1
  end
end

local LSP = require("abcql.lsp")
local status
vim.wait(10000, function()
  LSP.schema_status("test", function(s)
    status = s
  end)
  return status ~= nil and status.status ~= "loading"
end, 100)
check(status ~= nil and status.status == "loaded", "schema loaded: " .. vim.inspect(status))

local client = vim.lsp.get_client_by_id(LSP.get_client_id("test") or -1)
check(client ~= nil, "client started (" .. (client and table.concat(client.config.cmd, " ") or "none") .. ")")

local function complete(line, character)
  local labels = {}
  if not client then
    return labels
  end
  local response = client:request_sync("textDocument/completion", {
    textDocument = { uri = vim.uri_from_bufnr(current_buf) },
    position = { line = line, character = character },
  }, 5000, current_buf)
  for _, item in ipairs(response and response.result or {}) do
    labels[item.label] = true
  end
  return labels
end

check(complete(0, 7)["first_name"], "completes a column of employees")
vim.api.nvim_buf_set_lines(current_buf, 0, 1, false, { "SELECT * FROM dep" })
check(complete(0, 17)["departments"], "completes a table")

vim.wait(5000, function()
  return #vim.diagnostic.get(current_buf) > 0
end)
local diagnostics = vim.diagnostic.get(current_buf)
check(
  #diagnostics == 1 and diagnostics[1].lnum == 1 and diagnostics[1].message:find("no_such_table", 1, true) ~= nil,
  "flags the unknown table: " .. vim.inspect(vim.tbl_map(function(d)
    return d.message
  end, diagnostics))
)
print()

print("\n=== Waiting for async results... ===")

-- Keep running for async callbacks
vim.defer_fn(function()
  vim.ui.select = original_vim_ui_select
  print("\n=== All tests completed ===")
  if lsp_failures > 0 then
    vim.cmd("cquit 1")
  end
  vim.cmd("qa!")
end, 2000)
