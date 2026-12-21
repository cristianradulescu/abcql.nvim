describe("ui.sticky_header", function()
  local Sticky = require("abcql.ui.sticky_header")
  local buf, win

  before_each(function()
    vim.cmd("enew")
    win = vim.api.nvim_get_current_win()
    buf = vim.api.nvim_get_current_buf()
    vim.bo[buf].buftype = "nofile"
    local lines = { " id  name ", " ──────── " }
    for i = 1, 200 do
      table.insert(lines, string.format(" %d  row", i))
    end
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  end)

  after_each(function()
    Sticky.hide()
  end)

  local function floats()
    local found = {}
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.api.nvim_win_get_config(w).relative ~= "" then
        table.insert(found, w)
      end
    end
    return found
  end

  it("is hidden while the header line is on screen", function()
    Sticky.update(win, 1)
    assert.equals(0, #floats())
  end)

  it("shows the header line, one line high with no border, underlined like the rule", function()
    local winborder = vim.o.winborder
    vim.o.winborder = "rounded"
    vim.api.nvim_win_call(win, function()
      vim.fn.winrestview({ topline = 50, lnum = 50 })
    end)
    Sticky.update(win, 1)
    local f = floats()
    assert.equals(1, #f)
    local config = vim.api.nvim_win_get_config(f[1])
    assert.equals(1, config.height)
    assert.equals(vim.api.nvim_win_get_width(win), config.width)
    assert.is_true(config.border == nil or config.border == "none" or vim.tbl_isempty(config.border))
    assert.equals(buf, vim.api.nvim_win_get_buf(f[1]))
    assert.equals(1, vim.api.nvim_win_call(f[1], vim.fn.winsaveview).topline)
    local winhl = vim.wo[f[1]].winhighlight
    assert.truthy(winhl:find("NormalFloat:AbcqlResultsNormal", 1, true))
    assert.truthy(winhl:find("AbcqlHeader:AbcqlStickyHeader", 1, true))
    assert.truthy(winhl:find("AbcqlBorder:AbcqlStickyBorder", 1, true))
    vim.o.winborder = winborder
  end)
end)
