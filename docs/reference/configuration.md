# Configuration options

Every option is optional. `setup()` with no arguments uses the defaults below.

```lua
require("abcql").setup({
  datasources = {},          -- name = DSN string, or a table (see Datasources)
  default = nil,             -- datasource attached to SQL buffers automatically
  backend = {
    path = nil,              -- custom path to abcql-backend (default: <plugin>/bin/abcql-backend)
    timeout_ms = 30000,      -- per-statement timeout
  },
  ui = {
    results_height = 0.4,    -- fraction of the screen (< 1) or a number of lines
    tree_width = 30,         -- datasource tree width in columns
    icons = true,            -- Nerd Font icons in the tree; false for plain ASCII
    cell_max_width = 50,     -- cut wider cells (K shows the full value)
    table_style = "minimal", -- "minimal" (header rule only) | "boxed" (borders around every cell)
    row_numbers = true,      -- number the result rows (as shown, after sort/filter)
    column_types = true,     -- column types in a row under the header
    run_marker = "sign",     -- last run statement(s): "sign" (sign-column bar) | "line" (background)
  },
  query = {
    confirm = "writes",      -- "always" | "writes" | "never"
    max_rows = 1000,         -- rows fetched for a statement without a LIMIT (0 = unlimited)
    auto_limit = nil,        -- LIMIT added to SELECTs without one; nil = max_rows, 0/false = off
    auto_attach = true,      -- reuse the last picked datasource for new SQL buffers
    treesitter = true,       -- use the tree-sitter sql parser for statement boundaries if installed
    lint_dangerous = true,   -- warn about and always confirm UPDATE/DELETE without WHERE, TRUNCATE
    session = "oneshot",     -- "persistent": one connection per SQL buffer (MySQL only)
    history_rows = true,     -- false: history keeps the SQL and outcome, not the result rows
  },
})
```

## Top level

| Option | Default | Description |
|---|---|---|
| `datasources` | `{}` | Datasources defined in code. Usually kept in `.abcql.lua` instead. See [Datasources](/guide/datasources) |
| `default` | `nil` | Name of the datasource attached to SQL buffers on open. The user file and `.abcql.lua` can set it too, and the later one wins |

## `backend`

| Option | Default | Description |
|---|---|---|
| `path` | `nil` | Path to `abcql-backend`. By default `bin/abcql-backend` next to the plugin |
| `timeout_ms` | `30000` | Per-statement timeout. In a persistent session it sends `KILL QUERY` and keeps the connection |

## `ui`

| Option | Default | Description |
|---|---|---|
| `results_height` | `0.4` | Results panel height: a fraction of the screen when below 1, otherwise lines |
| `tree_width` | `30` | Tree panel width in columns |
| `icons` | `true` | Nerd Font icons in the tree |
| `cell_max_width` | `50` | Maximum column width in the results table |
| `table_style` | `"minimal"` | `"minimal"` or `"boxed"` |
| `row_numbers` | `true` | Row-number gutter in results |
| `column_types` | `true` | Row of column types under the results header |
| `run_marker` | `"sign"` | How the last run statements are marked: `"sign"` (sign-column bar and coloured line numbers) or `"line"` (line background) |

## `query`

| Option | Default | Per-datasource flag | Description |
|---|---|---|---|
| `confirm` | `"writes"` | `confirm` | When to show the confirmation float. Dangerous statements are always confirmed |
| `max_rows` | `1000` | | Row cap for statements the auto-LIMIT leaves alone. `0` = unlimited |
| `auto_limit` | `nil` | `auto_limit` | LIMIT added to plain SELECTs without one. `nil` uses `max_rows`, `0`/`false` turns it off |
| `auto_attach` | `true` | | Reuse the last picked datasource for buffers without one |
| `treesitter` | `true` | | Use tree-sitter statement boundaries when the parser is installed and the buffer parses cleanly |
| `lint_dangerous` | `true` | `lint_dangerous` | Dangerous-statement lint (diagnostics and forced confirmation) |
| `session` | `"oneshot"` | `session` | `"persistent"` keeps one MySQL connection per buffer |
| `history_rows` | `true` | `history_rows` | Store result rows in history |

A per-datasource flag always beats the `query` option. Other datasource-only flags are
`readonly`, `highlight`, `proxy` and `secret`. See [Datasource flags](/guide/datasources#datasource-flags).

## Config files

`.abcql.lua` (in the working directory) and `~/.config/nvim/abcql/datasources.lua` return a table
with `datasources` and an optional `default`:

```lua
return {
  default = "dev",
  datasources = {
    dev = "mysql://user:password@localhost:3306/myapp_dev",
    prod = { dsn = "mysql://user@db:3306/myapp?tls=true", readonly = true, secret = { service = "abcql", account = "prod" } },
  },
}
```

Files are read with `vim.secure.read`, so Neovim asks you to trust a new or changed file once.
