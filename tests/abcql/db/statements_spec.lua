-- Statement splitting, classification and the dangerous lint are tested in Go
-- (backend/internal/sqltext); only the tree-sitter splitter is Lua.
local Statements = require("abcql.db.statements")

-- language.add returns nil (rather than raising) when no parser is installed
local ok, added = pcall(vim.treesitter.language.add, "sql")
local has_parser = ok and added
local describe_treesitter = has_parser and describe or pending

describe("Statements", function()
  it("returns nil without a parseable buffer", function()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "-- nothing" })
    assert.is_nil(Statements.split_treesitter(buf))
    vim.api.nvim_buf_delete(buf, { force = true })
  end)
end)

describe_treesitter("Statements.split_treesitter", function()
  it("splits statements by node columns, also on a shared line", function()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "SELECT 1; SELECT 2;", "", "SELECT", "  3;" })
    local statements = Statements.split_treesitter(buf)
    assert.are.same({
      { text = "SELECT 1", start_line = 1, start_col = 0, end_line = 1 },
      { text = "SELECT 2", start_line = 1, start_col = 10, end_line = 1 },
      { text = "SELECT\n  3", start_line = 3, start_col = 0, end_line = 4 },
    }, statements)
    vim.api.nvim_buf_delete(buf, { force = true })
  end)
end)
