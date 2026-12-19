local Status = require("abcql.ui.status")

describe("abcql.ui.status", function()
  local bufnr
  local ns = vim.api.nvim_create_namespace("abcql_run_status")

  before_each(function()
    package.loaded["abcql.config"] = nil
    Status.clear()
    bufnr = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "SELECT 1", "FROM t;", "", "SELECT 2;" })
  end)

  local function groups()
    local out = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, { details = true })) do
      out[m[2] + 1] = m[4].line_hl_group or m[4].sign_hl_group
    end
    return out
  end

  it("marks every line of a successful statement with a green sign and line number", function()
    Status.done({ bufnr = bufnr, start_line = 1, end_line = 2 }, nil)
    assert.same({ "AbcqlRunOkSign", "AbcqlRunOkSign" }, groups())
    local mark = vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, { details = true })[1][4]
    assert.equals("▎", vim.trim(mark.sign_text))
    assert.equals("AbcqlRunOkSign", mark.number_hl_group)
  end)

  it("colours the lines' background with ui.run_marker = 'line'", function()
    require("abcql.config").setup({ ui = { run_marker = "line" } })
    Status.done({ bufnr = bufnr, start_line = 1, end_line = 2 }, nil)
    assert.same({ "AbcqlRunOk", "AbcqlRunOk" }, groups())
    Status.done({ bufnr = bufnr, start_line = 4, end_line = 4 }, "boom")
    assert.same({ [4] = "AbcqlRunError" }, groups())
  end)

  it("marks a failed statement red", function()
    Status.done({ bufnr = bufnr, start_line = 4, end_line = 4 }, "boom")
    assert.same({ [4] = "AbcqlRunErrorSign" }, groups())
  end)

  it("keeps only the last executed statement marked", function()
    Status.done({ bufnr = bufnr, start_line = 1, end_line = 2 }, nil)
    Status.running({ bufnr = bufnr, start_line = 4, end_line = 4 })
    assert.same({ [4] = "AbcqlRunRunningSign" }, groups())
    Status.done({ bufnr = bufnr, start_line = 4, end_line = 4 }, nil)
    assert.same({ [4] = "AbcqlRunOkSign" }, groups())
  end)

  it("marks every statement of a batch, each by its outcome", function()
    Status.done({ bufnr = bufnr, start_line = 4, end_line = 4 }, nil)
    Status.done_all({
      { mark = { bufnr = bufnr, start_line = 1, end_line = 2 } },
      { mark = { bufnr = bufnr, start_line = 4, end_line = 4 }, err = "boom" },
    })
    assert.same({ "AbcqlRunOkSign", "AbcqlRunOkSign", nil, "AbcqlRunErrorSign" }, groups())
  end)

  it("puts an error on the editor line and drops it with the marker", function()
    Status.error_at(bufnr, 3, 7, 8, "Undeclared variable: z")
    local found = vim.diagnostic.get(bufnr, { namespace = Status.diagnostic_ns })
    assert.are.same({ 3, 7, "Undeclared variable: z" }, { found[1].lnum, found[1].col, found[1].message })
    Status.running({ bufnr = bufnr, start_line = 4, end_line = 4 })
    assert.are.same({}, vim.diagnostic.get(bufnr, { namespace = Status.diagnostic_ns }))
  end)

  it("ignores a missing mark and clamps lines past the buffer end", function()
    Status.done(nil, nil)
    Status.done({ bufnr = bufnr, start_line = 4, end_line = 99 }, nil)
    assert.same({ [4] = "AbcqlRunOkSign" }, groups())
  end)
end)
