describe("ui.vertical", function()
  local Vertical = require("abcql.ui.vertical")
  local highlights = require("abcql.ui.highlights")

  it("right-aligns the names so the values share a column", function()
    local layout = Vertical.layout({ "id", "last_name" }, 2, 1000)
    assert.are.same({
      "    1 ",
      "             id  1",
      "      last_name  Zielinski",
      "    2 ",
      "             id  2",
      "      last_name  NULL",
    }, Vertical.lines(layout, { { "1", "Zielinski" }, { "2", vim.NIL } }))
    assert.are.equal(17, layout.value_col)
  end)

  it("maps lines to records and fields, and back", function()
    local layout = Vertical.layout({ "a", "b" }, 2, 2)
    assert.are.same({ 1 }, { Vertical.locate(layout, 1) })
    assert.are.same({ 1, 2 }, { Vertical.locate(layout, 3) })
    assert.are.same({ 2 }, { Vertical.locate(layout, 4) })
    assert.are.same({ 2, 1 }, { Vertical.locate(layout, 5) })
    assert.are.same({}, { Vertical.locate(layout, 7) })
    assert.are.equal(4, Vertical.line_of(layout, 2))
    assert.are.equal(6, Vertical.line_of(layout, 2, 2))
  end)

  it("cuts long names before their marks", function()
    local long = string.rep("n", 48)
    local names = Vertical.short_names({ long, "a\nb" })
    assert.are.same({ string.rep("n", 27) .. "...", "a b" }, names)
  end)

  it("keeps a value on one line and cuts it at whole characters", function()
    local layout = Vertical.layout({ "v" }, 1, 1)
    local function value(text)
      return Vertical.lines(layout, { { text } })[2]:sub(layout.names[1].value + 1)
    end
    assert.are.equal("one two three", value("one\ntwo\r\nthree"))
    assert.are.equal(string.rep("x", 1000), value(string.rep("x", 1000)))
    assert.are.equal(string.rep("x", 1000) .. "...", value(string.rep("x", 1001)))
    assert.are.equal(string.rep("é", 1000), value(string.rep("é", 1000)))
    assert.are.equal(string.rep("😀", 1000) .. "...", value(string.rep("😀", 5000)))
  end)

  it("starts a value after the bytes of a multibyte name", function()
    local layout = Vertical.layout({ "≈ país ▲", "id" }, 1, 1)
    local lines = Vertical.lines(layout, { { "Perú", "1" } })
    assert.are.equal("Perú", lines[2]:sub(Vertical.value_start(layout, 1) + 1))
    assert.are.equal("1", lines[3]:sub(Vertical.value_start(layout, 2) + 1))
    assert.are.equal(0, Vertical.value_start(layout, nil))
  end)

  it("uses the header's groups for names and marks, and the value's type for values", function()
    local buf = vim.api.nvim_create_buf(false, true)
    local rows = { { "abc", vim.NIL, "2024-01-02" } }
    local layout = Vertical.layout({ "≈ name", "gone ▲", "born" }, 1, 1)
    local lines = Vertical.lines(layout, rows)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    Vertical.highlight(buf, layout, lines, rows, { sorted = 2, filtered = { true } })
    local seen, rule = {}, nil
    for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, highlights.ns, 0, -1, { details = true })) do
      local details = mark[4]
      if details.virt_text then
        rule = { mark[2], mark[3], details.virt_text[1][2], details.virt_text_pos }
      elseif mark[2] > 0 then
        table.insert(seen, { details.hl_group, lines[mark[2] + 1]:sub(mark[3] + 1, details.end_col) })
      end
    end
    assert.are.same({ 0, 3, "AbcqlHeaderSeparator", "overlay" }, rule)
    assert.are.same({
      { "AbcqlFilterMark", "≈" },
      { "AbcqlHeader", " name" },
      { "AbcqlString", "abc" },
      { "AbcqlHeaderSorted", "gone ▲" },
      { "AbcqlNull", "NULL" },
      { "AbcqlHeader", "born" },
      { "AbcqlDate", "2024-01-02" },
    }, seen)
  end)
end)
