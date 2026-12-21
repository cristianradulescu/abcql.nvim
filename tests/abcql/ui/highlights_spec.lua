describe("ui.highlights", function()
  local Highlights = require("abcql.ui.highlights")
  local Format = require("abcql.ui.format")

  it("column_starts is not skewed by multibyte header text", function()
    local widths = { 9, 5 }
    local header = Format.format_row({ "post_id ▼", "name" }, widths)
    local row = Format.format_row({ "19", "Alice" }, widths)
    local h = Highlights.column_starts(header, widths)
    local r = Highlights.column_starts(row, widths)
    assert.equals("name", header:sub(h[2].start, h[2].start + 3))
    assert.equals("Alice", row:sub(r[2].start, r[2].start + 4))
  end)

  it("highlights data cells right of a sorted column from their first character", function()
    local buf = vim.api.nvim_create_buf(false, true)
    local widths = { 9, 5 }
    local lines = {
      Format.create_top_border(widths),
      Format.format_row({ "post_id ▼", "name" }, widths),
      Format.create_separator(widths),
      Format.format_row({ "19", "Alice" }, widths),
      Format.create_bottom_border(widths),
    }
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    Highlights.apply_highlights(buf, { headers = { "post_id ▼", "name" }, rows = { { "19", "Alice" } } }, 0, widths)
    local marks = vim.api.nvim_buf_get_extmarks(buf, -1, { 3, 0 }, { 3, -1 }, { details = true })
    local found
    for _, m in ipairs(marks) do
      if m[4].hl_group == "AbcqlString" then
        found = m
      end
    end
    assert.is_not_nil(found)
    assert.equals("Alice", lines[4]:sub(found[3] + 1, found[4].end_col))
  end)

  it("marks only SQL NULL (vim.NIL) as NULL, not the text 'NULL'", function()
    local buf = vim.api.nvim_create_buf(false, true)
    local widths = { 4, 4 }
    local lines = {
      Format.create_top_border(widths),
      Format.format_row({ "a", "b" }, widths),
      Format.create_separator(widths),
      Format.format_row({ vim.NIL, "NULL" }, widths),
      Format.create_bottom_border(widths),
    }
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    assert.equals("│ NULL │ NULL │", lines[4])
    Highlights.apply_highlights(buf, { headers = { "a", "b" }, rows = { { vim.NIL, "NULL" } } }, 0, widths)
    local groups = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, { 3, 0 }, { 3, -1 }, { details = true })) do
      if m[4].hl_group == "AbcqlNull" or m[4].hl_group == "AbcqlString" then
        groups[m[3]] = m[4].hl_group
      end
    end
    local null_col = lines[4]:find("NULL", 1, true) - 1
    local text_col = lines[4]:find("NULL", null_col + 2, true) - 1
    assert.equals("AbcqlNull", groups[null_col])
    assert.equals("AbcqlString", groups[text_col])
  end)

  it("highlights right-aligned numbers and dates in a minimal table, stripes stopping at its edge", function()
    local buf = vim.api.nvim_create_buf(false, true)
    local layout = Format.layout("minimal")
    local widths = { 4, 10 }
    local aligns = { "right", "left" }
    local lines = {
      Format.format_row({ "id", "hired" }, widths, layout, aligns),
      Format.create_header_rule(widths, layout),
      Format.format_row({ "7", "2024-01-31" }, widths, layout, aligns),
    }
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    assert.equals("    7  2024-01-31 ", lines[3])
    Highlights.apply_highlights(
      buf,
      { headers = { "id", "hired" }, rows = { { "7", "2024-01-31" } } },
      0,
      widths,
      layout
    )
    local found = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, { 2, 0 }, { 2, -1 }, { details = true })) do
      found[m[4].hl_group] = lines[3]:sub(m[3] + 1, m[4].end_col)
    end
    assert.equals("7", found.AbcqlNumber)
    assert.equals("2024-01-31", found.AbcqlDate)
    assert.equals(lines[3], found.AbcqlRowOdd)
  end)

  it("dims the row-number gutter", function()
    local buf = vim.api.nvim_create_buf(false, true)
    local layout = Format.with_gutter(Format.layout("minimal"), 2)
    local widths = { 4 }
    local lines = {
      Format.format_row({ "name" }, widths, layout),
      Format.create_header_rule(widths, layout),
      Format.format_row({ "ann" }, widths, layout, nil, 12),
    }
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    assert.equals("     name ", lines[1])
    assert.equals(" 12  ann  ", lines[3])
    Highlights.apply_highlights(buf, { headers = { "name" }, rows = { { "ann" } } }, 0, widths, layout)
    local found = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, { 2, 0 }, { 2, -1 }, { details = true })) do
      found[m[4].hl_group] = lines[3]:sub(m[3] + 1, m[4].end_col)
    end
    assert.equals(" 12", found.AbcqlRowNumber)
    assert.equals("ann", found.AbcqlString)
  end)

  it("underlines the sticky header's groups in the header rule's colour", function()
    for _, name in ipairs({ "AbcqlStickyHeader", "AbcqlStickyBorder" }) do
      vim.api.nvim_set_hl(0, name, {})
    end
    vim.api.nvim_set_hl(0, "AbcqlHeaderSeparator", { fg = "#444a73" })
    Highlights.setup()
    local header = vim.api.nvim_get_hl(0, { name = "AbcqlStickyHeader" })
    local border = vim.api.nvim_get_hl(0, { name = "AbcqlStickyBorder" })
    assert.is_true(header.bold)
    assert.is_true(header.underline)
    assert.equals(0x444a73, header.sp)
    assert.is_true(border.underline)
    assert.equals(0x444a73, border.sp)
  end)

  it("keeps the border off the header text, so the header doesn't inherit its colour", function()
    local buf = vim.api.nvim_create_buf(false, true)
    local layout = Format.with_gutter(Format.layout("minimal"), 2)
    local widths = { 6, 4 }
    local lines = {
      Format.format_row({ "emp_no", "name" }, widths, layout),
      Format.create_header_rule(widths, layout),
      Format.format_row({ "1", "ann" }, widths, layout, nil, 1),
    }
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    Highlights.apply_highlights(buf, { headers = { "emp_no", "name" }, rows = { { "1", "ann" } } }, 0, widths, layout)
    local covered = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, { 0, 0 }, { 0, -1 }, { details = true })) do
      for col = m[3], m[4].end_col - 1 do
        assert.is_nil(covered[col], "byte " .. col .. " has two header-line highlights")
        covered[col] = m[4].hl_group
      end
    end
    local header = lines[1]
    local emp = header:find("emp_no", 1, true) - 1
    assert.equals("AbcqlHeader", covered[emp])
    assert.equals("AbcqlHeader", covered[header:find("name", 1, true) - 1])
    assert.equals("AbcqlBorder", covered[0])
    assert.equals("AbcqlBorder", covered[emp + 6])
  end)

  it("draws a group's colour on the chip background, and again after a colorscheme change", function()
    Highlights.setup()
    vim.api.nvim_set_hl(0, "AbcqlChip", { bg = "#2f334d" })
    vim.api.nvim_set_hl(0, "AbcqlSuccess", { fg = "#c3e88d", bold = true })
    local name = Highlights.chip_group("AbcqlSuccess")
    assert.equals("AbcqlChipSuccess", name)
    local hl = vim.api.nvim_get_hl(0, { name = name })
    assert.equals(0xc3e88d, hl.fg)
    assert.equals(0x2f334d, hl.bg)
    assert.is_true(hl.bold)
    assert.equals("AbcqlChip", Highlights.chip_group(nil))
    -- derived from the new colours once setup runs again
    vim.api.nvim_set_hl(0, "AbcqlSuccess", { fg = "#00ff00" })
    Highlights.setup()
    Highlights.chip_group("AbcqlSuccess")
    assert.equals(0x00ff00, vim.api.nvim_get_hl(0, { name = name }).fg)
  end)

  it("tints the results bar from Normal towards Title, or uses StatusLine without a background", function()
    local normal = vim.api.nvim_get_hl(0, { name = "Normal" })
    local title = vim.api.nvim_get_hl(0, { name = "Title" })
    vim.api.nvim_set_hl(0, "Normal", { fg = "#ffffff", bg = "#000000" })
    vim.api.nvim_set_hl(0, "Title", { fg = "#6432ff" })
    vim.api.nvim_set_hl(0, "AbcqlResultsBar", {})
    Highlights.setup_results_bar()
    assert.equals(0x140a33, vim.api.nvim_get_hl(0, { name = "AbcqlResultsBar" }).bg)

    vim.api.nvim_set_hl(0, "Normal", { fg = "#ffffff" })
    vim.api.nvim_set_hl(0, "AbcqlResultsBar", {})
    Highlights.setup_results_bar()
    assert.equals("StatusLine", vim.api.nvim_get_hl(0, { name = "AbcqlResultsBar" }).link)

    vim.api.nvim_set_hl(0, "Normal", normal)
    vim.api.nvim_set_hl(0, "Title", title)
  end)

  it("marks the sorted header and the filter glyph of a filtered one", function()
    local buf = vim.api.nvim_create_buf(false, true)
    local layout = Format.layouts.minimal
    local widths = { 6, 6 }
    local headers = { "≈ name", "id ▲" }
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, {
      Format.format_row(headers, widths, layout),
      Format.create_header_rule(widths, layout),
      Format.format_row({ "a", "1" }, widths, layout),
    })
    Highlights.apply_highlights(
      buf,
      { headers = headers, rows = { { "a", "1" } } },
      0,
      widths,
      layout,
      { sorted = 2, filtered = { [1] = true } }
    )
    local line = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]
    local got = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, Highlights.ns, { 0, 0 }, { 0, -1 }, { details = true })) do
      if m[4].hl_group ~= "AbcqlBorder" then
        table.insert(got, { m[4].hl_group, line:sub(m[3] + 1, m[4].end_col) })
      end
    end
    assert.are.same(
      { { "AbcqlFilterMark", "≈" }, { "AbcqlHeader", " name" }, { "AbcqlHeaderSorted", "id ▲" } },
      got
    )
  end)
end)
