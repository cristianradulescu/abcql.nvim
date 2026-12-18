# Installation

## Requirements

- Neovim 0.11.0 or later
- Go 1.26 or later (to build `abcql-backend`)

No other Neovim plugin is needed.

## Build the backend (required)

::: warning Required step
`abcql.nvim` runs every query through `abcql-backend`, a Go binary in the plugin's `backend/`
directory. Nothing runs until it is built:

```sh
make build
```

**Run it again after every plugin update.** The Lua side and the backend share a protocol and must
come from the same release. A binary from another release is refused with:

```
abcql-backend is <x>, abcql.nvim is <y>: run "make build" in the plugin directory
```

The check runs once per Neovim session, so restart Neovim after rebuilding.
:::

`make build` writes `bin/abcql-backend` next to the plugin, which is where the plugin looks for it.
To use a binary somewhere else, set `backend.path` in `setup()`.

## lazy.nvim

```lua
{
  "cristianradulescu/abcql.nvim",
  version = "*", -- latest release; remove it to follow the main branch
  build = "make build",
  config = function()
    require("abcql").setup({
      -- every option is optional, see the Configuration reference
    })

    local abcql_ui = require("abcql.ui")
    vim.keymap.set("n", "<leader>SS", function() abcql_ui.open() end, { desc = "abcql open" })
    vim.keymap.set("n", "<leader>SC", function() abcql_ui.close() end, { desc = "abcql close" })
    vim.keymap.set("n", "<leader>ST", function() abcql_ui.toggle_tree() end, { desc = "abcql tree" })
    vim.keymap.set("n", "<leader>SR", function() abcql_ui.toggle_results() end, { desc = "abcql results" })
    vim.keymap.set("n", "<leader>Se", function() require("abcql.db.query").execute_query_at_cursor() end, { desc = "abcql execute query" })
    vim.keymap.set("x", "<leader>Se", "<Esc><Cmd>AbcqlQueryRunSelection<CR>", { desc = "abcql execute selection" })
    vim.keymap.set("n", "<leader>SE", function() require("abcql.db.query").execute_buffer() end, { desc = "abcql execute whole buffer" })
    vim.keymap.set("n", "<leader>SD", function() require("abcql.db").activate_datasource(vim.api.nvim_get_current_buf()) end, { desc = "abcql activate datasource" })
    vim.keymap.set("n", "<leader>SH", function() require("abcql.history").pick() end, { desc = "abcql query history" })
    vim.keymap.set("n", "<leader>Sxc", function() require("abcql.export").export_current("csv") end, { desc = "abcql export csv" })
    vim.keymap.set("n", "<leader>Sxj", function() require("abcql.export").export_current("json") end, { desc = "abcql export json" })
  end,
}
```

The plugin sets no global key mappings itself. The `<leader>S…` keys above are only a suggestion and
are used as examples in the rest of these docs. Every action is also available as an
[`:Abcql…` command](/reference/commands).

::: tip Visual mode mapping
To run a selection from a mapping, leave visual mode first (`<Esc>`) so the `'<` / `'>` marks the
command reads are set. Otherwise it runs the previous selection.
:::

## Check the install

```vim
:checkhealth abcql
```

This checks that the backend binary exists, runs, and matches the plugin version. It also reports
whether the tree-sitter `sql` parser is installed, whether your datasource config is valid, and
whether a keyring is available. See [Troubleshooting](./troubleshooting).

## Versions

The plugin and the backend share one [Semantic Versioning](https://semver.org) version, published as
git tags (`v2.1.0`). `version = "*"` in lazy.nvim follows the latest release. What a minor or patch
release will not break is listed in [Versioning & releases](/development/releasing#public-interface).
