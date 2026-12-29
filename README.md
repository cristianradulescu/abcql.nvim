# abcql.nvim

> **A Better Client for Query Languages — inside Neovim.**

`abcql.nvim` is a modern, DataGrip and DBeaver inspired database client built entirely for Neovim.  
Run SQL queries, explore schemas, inspect results, and manage connections — all from your favorite editor.

![Overview](./abcql-overview.png)

Full user and developer documentation (guides, reference, architecture, processes) lives in
[`docs/`](docs/): run `make docs-dev` to browse it locally.

---

## Features

- Connect to MySQL servers and SQLite database files via connection strings
- Manage multiple datasources/environments, with a per-project default and per-file
  `-- abcql: <name>` overrides so `.sql` files attach themselves
- Run the statement under the cursor, a visual selection, or a whole file; cancel long queries
- Confirmation prompts only for statements that write (configurable), `readonly` datasources
- Dangerous-statement lint: UPDATE/DELETE without WHERE and TRUNCATE get a warning while editing
  and always ask for confirmation before running
- Results panel with cell popup/yank, cell motions, row cap, and a context winbar
  (datasource, statement, row count, duration)
- Results as a grid or vertically, one line per field (`x`), for wide rows
- Schema and table explorer (toggle with `<leader>ST`; hidden by default) with reload, filter,
  and yank/insert of qualified names
- Query history with a picker to re-run or paste past queries
- Export query results to CSV, TSV, and JSON formats
- SQL completion with LSP support (databases, tables, columns, keywords)
- Queries run through `abcql-backend`, a small Go binary bundled in this repo that talks to the
  database directly (no `mysql`/`sqlite3` CLI required) — see [Backend](#backend)

---

## Installation

Requires Neovim >= 0.11.0 and Go >= 1.26 (to build the backend). No other plugins are needed.

> **Required step: build the backend.** `abcql.nvim` ships with `abcql-backend`, a Go binary that
> executes your queries, and nothing runs until it is built. Run `make build` in the plugin directory
> (or set `build = "make build"` in your plugin manager spec). **Re-run it after every plugin
> update**: the Go backend and the Lua side must match, and a stale binary can fail or misbehave.
> See [Backend](#backend).

### Using [lazy.nvim](https://github.com/folke/lazy.nvim)

```lua
{
  "cristianradulescu/abcql.nvim",
  version = "*", -- latest release (see Versioning); remove it to follow the main branch
  build = "make build",
  config = function()
    -- Every option is optional; these are the defaults
    require("abcql").setup({
      datasources = {},         -- name = DSN or table; usually kept in .abcql.lua instead (see Datasources)
      default = nil,            -- datasource attached to SQL buffers automatically
      backend = {
        path = nil,             -- custom path to abcql-backend
        timeout_ms = 30000,     -- per-query timeout
      },
      ui = {
        results_height = 0.4,   -- fraction of the screen (< 1) or absolute number of lines
        tree_width = 0.3,       -- fraction of the screen (< 1) or absolute number of columns
        icons = true,           -- Nerd Font icons in the tree; false for plain ASCII
        cell_max_width = 50,    -- truncate wider cells (K shows the full value)
        table_style = "minimal", -- "minimal" (header rule only) | "boxed" (borders around every cell)
        row_numbers = true,     -- number the result rows (1..n as shown, after sort/filter)
        run_marker = "sign",    -- last run statement(s): "sign" (sign-column bar) | "line" (background)
      },
      query = {
        confirm = "writes",     -- "always" | "writes" | "never": when to show the confirmation prompt
        max_rows = 1000,        -- rows fetched for a statement without a LIMIT (0 = unlimited)
        auto_limit = nil,       -- LIMIT added to SELECTs without one; nil = max_rows, 0/false = off
        auto_attach = true,     -- reuse the last picked datasource for new SQL buffers
        treesitter = true,      -- use the tree-sitter sql parser for statement boundaries if installed
        lint_dangerous = true,  -- warn about and always confirm UPDATE/DELETE without WHERE and TRUNCATE
        session = "oneshot",    -- "persistent": one connection per SQL buffer kept across runs (MySQL only)
        history_rows = true,    -- false: query history keeps the SQL and outcome, not the result rows
      },
    })

    local abcql_ui = require("abcql.ui")
    vim.keymap.set({ "n" }, "<leader>SS", function() abcql_ui.open() end, { desc = "abcql open" })
    vim.keymap.set({ "n" }, "<leader>SC", function() abcql_ui.close() end, { desc = "abcql close" })
    vim.keymap.set({ "n" }, "<leader>ST", function() abcql_ui.toggle_tree() end, { desc = "abcql tree" })
    vim.keymap.set({ "n" }, "<leader>SR", function() abcql_ui.toggle_results() end, { desc = "abcql results" })
    vim.keymap.set({ "n" }, "<leader>Se", function() require("abcql.db.query").execute_query_at_cursor() end, { desc = "abcql execute query" })
    vim.keymap.set({ "x" }, "<leader>Se", "<Esc><Cmd>AbcqlQueryRunSelection<CR>", { desc = "abcql execute selection" })
    vim.keymap.set({ "n" }, "<leader>SE", function() require("abcql.db.query").execute_buffer() end, { desc = "abcql execute whole buffer" })
    vim.keymap.set({ "n" }, "<leader>SD", function() require("abcql.db").activate_datasource(vim.api.nvim_get_current_buf()) end, { desc = "abcql activate datasource" })
    vim.keymap.set({ "n" }, "<leader>SH", function() require("abcql.history").pick() end, { desc = "abcql query history" })
    vim.keymap.set({ "n" }, "<leader>Sxc", function() require("abcql.export").export_current("csv") end, { desc = "abcql export csv" })
    vim.keymap.set({ "n" }, "<leader>Sxj", function() require("abcql.export").export_current("json") end, { desc = "abcql export json" })
  end
}
```

---

## Versioning

abcql.nvim follows [Semantic Versioning](https://semver.org). Releases are git tags (`v1.0.0`,
`v1.1.0`, ...), and every release is described in [CHANGELOG.md](CHANGELOG.md). The plugin and
`abcql-backend` are released together under one version: `make build` stamps it into the binary,
and `:checkhealth abcql` warns when the backend you built doesn't match the plugin.

- **Major** (`2.0.0`): something below stops working as before. Upgrade notes are in the changelog.
- **Minor** (`1.1.0`): new features, options, commands or export formats; existing configs keep
  working.
- **Patch** (`1.0.1`): bug fixes only.

The public interface that a minor or patch release won't break:

- the `:Abcql*` commands and their arguments
- `setup()` options, the datasource config files (`.abcql.lua`, `datasources.lua`), DSN syntax
  and datasource flags
- the default keys in the results panel and the tree, the `Abcql*` highlight groups, and the
  `User AbcqlDatasourceAttached` event
- the Lua functions used in the [installation example](#using-lazynvim): `require("abcql").setup`
  and `.version`, `abcql.ui` `open` / `close` / `toggle_tree` / `toggle_results`, `abcql.db.query`
  `execute_query_at_cursor` / `execute_buffer`, `abcql.db` `activate_datasource`, `abcql.history`
  `pick` and `abcql.export` `export_current`
- the `abcql-backend` CLI (`exec`, `serve`, `version`) and its JSON request/response protocol
- data on disk: a release reads the query history an older 1.x release wrote

Other `abcql.*` Lua modules are internal and may change in any release.

---

## Configuration

### Datasources

Datasources can be configured in three ways, with the following priority (highest first):

1. **Local config file** (`.abcql.lua` in current working directory) - project-specific
2. **User config file** (`~/.config/nvim/abcql/datasources.lua`) - global defaults

#### Using a Local Config File (Recommended)

Create a `.abcql.lua` file in your project root:

```lua
-- .abcql.lua
return {
  datasources = {
    dev = "mysql://user:password@localhost:3306/myapp_dev",
    test = "mysql://user:password@localhost:3306/myapp_test",
  },
}
```

#### SQLite

A SQLite datasource points at a database file instead of a server:

```lua
datasources = {
  app = "sqlite://data/app.db",          -- relative to Neovim's working directory
  archive = "sqlite:///var/lib/app.db",  -- absolute path (note the third slash)
  scratch = "sqlite://~/scratch.db",     -- ~ is expanded
},
```

The file must already exist (a mistyped path would otherwise create an empty database). Foreign
keys are enforced and a 5 s busy timeout is set; DSN query options are passed to the driver, e.g.
`sqlite:///app.db?_pragma=journal_mode(WAL)`. The file's tables live in the `main` schema, which is
what the tree and completion show as the database. Password, keyring and proxy settings don't
apply. BLOB values are shown as hex (`0xCAFE`).

You can use `:AbcqlConfigInit` to generate a template file, `:AbcqlDatasourceAdd` to add entries
to it interactively, and `:AbcqlDatasourceUpdate` to edit them later. Config files written by
these commands are created (or rewritten) with mode `0600`, atomically.

> **Important:** Add `.abcql.lua` to your `.gitignore` to avoid committing credentials.

#### Passwords with special characters

The password ends at the last `@` before the host, so `mysql://user:p@ss@host:3306/db` works as
written. Characters that end the host part or mean something else in a DSN (`/`, and to be safe
`?`, `#`, `%`, `:`) are written percent-encoded: `mysql://user:pa%2Fss%3F@host:3306/db` is the
password `pa/ss?`. The user name is decoded the same way. A `%` that is not followed by two hex
digits is kept as is. `:AbcqlDatasourceAdd` / `:AbcqlDatasourceUpdate` encode a password for you.

#### TLS (MySQL)

Without a `tls` option, MySQL connections use `tls=preferred`: TLS when the server offers it, but
**without verifying the server certificate**, falling back to plaintext when the server has no TLS.
That protects against passive sniffing only. For production, verify the server with `tls=true`
(or `tls=<name>` of a custom config); an explicit `tls=...` always wins, including `tls=false` to
turn encryption off:

```lua
prod = { dsn = "mysql://user@db.example.com:3306/myapp?tls=true", secret = { ... } },
```

#### Default Datasource and Per-File Overrides

When you run a statement in a SQL buffer that has no datasource yet, abcql resolves one in this
order and attaches it without prompting:

1. A `-- abcql: <name>` comment in the first 10 lines of the file (`-- abcql: datasource=<name>`
   also works)
2. `default = "<name>"` in `.abcql.lua` (or the user config, or `setup({ default = ... })`)
3. The datasource you picked most recently in this session (disable with
   `query.auto_attach = false`)
4. Otherwise the `vim.ui.select` picker opens

```lua
-- .abcql.lua
return {
  default = "dev",
  datasources = {
    dev = "mysql://user:password@localhost:3306/myapp_dev",
    prod = { dsn = "mysql://user:password@db:3306/myapp", readonly = true },
  },
}
```

`:AbcqlDatasourceAttach [name]` attaches a datasource explicitly (with tab completion); without a name it
opens the picker. The attached datasource is shown in the buffer's winbar.

#### Safety Flags

Table-style datasources accept these optional flags:

| Flag        | Values                          | Effect                                                                 |
|-------------|---------------------------------|------------------------------------------------------------------------|
| `readonly`  | `true`                          | Refuses INSERT/UPDATE/DELETE/DDL; shown as `[readonly]` in the winbar and `RO` in the tree |
| `confirm`   | `"always"`, `"writes"`, `"never"` | Overrides the global `query.confirm` policy for this datasource       |
| `highlight` | a highlight group name          | Colors the datasource name in the winbar and the tree (e.g. `"DiagnosticError"`) |
| `auto_limit`| a number, or `false`            | Overrides `query.auto_limit` for this datasource (see [Row limits](#row-limits)) |
| `lint_dangerous` | `true`, `false`            | Overrides the global `query.lint_dangerous` switch for this datasource |
| `session`   | `"persistent"`, `"oneshot"`    | Overrides `query.session` for this datasource (see [Persistent sessions](#persistent-sessions)) |
| `history_rows` | `true`, `false`             | Overrides `query.history_rows`: `false` keeps result rows out of [query history](#query-history) (the SQL and its outcome are still saved) |

```lua
prod = {
  dsn = "mysql://user@db-internal:3306/myapp?tls=true",
  secret = { service = "abcql", account = "prod-db-password" },
  readonly = true,
  confirm = "always",
  highlight = "DiagnosticError",
  history_rows = false,
},
```

#### SOCKS Proxy Support

To connect through a SOCKS proxy (e.g., SSH tunnel, VPN), use a table-style datasource config with a `proxy` field. `abcql-backend` dials the proxy natively — no external `proxychains4` dependency needed.

```lua
return {
  datasources = {
    prod = {
      dsn = "mysql://user:password@db-internal:3306/myapp",
      proxy = "socks5://127.0.0.1:1080",
    },
  },
}
```

Supported proxy types: `socks5://host:port`.

Environment variables work in the proxy field too: `proxy = "socks5://${PROXY_HOST}:${PROXY_PORT}"`.

#### Environment Variable Expansion

DSN strings support environment variable expansion using `${VAR_NAME}` syntax:

```lua
return {
  datasources = {
    dev = "${DATABASE_URL}",
    staging = "mysql://user:${DB_PASSWORD}@staging:3306/myapp",
  },
}
```

#### Linux Keyring Secrets

On Linux you can keep database passwords out of config files and environment variables, in the
keyring that implements the freedesktop Secret Service: GNOME Keyring, KDE Wallet, or KeePassXC
with its Secret Service integration. `abcql-backend` talks to it over D-Bus; no other tool is
needed.

1. Store the secret in the keyring: `:AbcqlDatasourceAdd` / `:AbcqlDatasourceUpdate` can do it for
   you, or use `secret-tool` (package `libsecret-tools`) or any keyring UI, with the attributes
   `service` and `account`:

```bash
secret-tool store --label="abcql prod password" service abcql account prod-db-password
```

2. Reference it from datasource config:

```lua
return {
  datasources = {
    prod = {
      dsn = "mysql://user@db-internal:3306/myapp",
      secret = {
        service = "abcql",
        account = "prod-db-password",
      },
    },
  },
}
```

`provider` is optional: `"secret-tool"` (the default, the name earlier releases used) and
`"secret-service"` both mean the Secret Service.

The secret is looked up the first time the datasource is used (attaching it, which loads the
schema for completion, or running a query), not at startup, and then kept in memory for the rest
of the session; `:AbcqlDatasourceReload` drops it, so it is looked up again on next use. A lookup
that fails (secret missing, keyring locked) is shown as that query's error and retried on the next
one. A locked keyring shows its unlock prompt; the whole lookup is given 20 seconds, and a prompt
not answered in time is dismissed and reported as a timeout. The secret travels over an encrypted
Secret Service session and is used as stored, leading or trailing spaces included; only one
trailing newline is dropped (`echo pw | secret-tool store ...` stores one).

#### Datasource Commands

- `:AbcqlDatasourceAttach [name]` - Attach a datasource to the current buffer (picker when no name)
- `:AbcqlDatasourceAdd [local|user]` - Add a datasource interactively (name, DSN without the
  password, the password, optional readonly / always-confirm / SOCKS proxy); it is appended to
  `.abcql.lua` or the user config (created from the template if missing), datasources are
  reloaded, and you can attach it to the current SQL buffer right away. The password is read
  separately with `inputsecret()`: not echoed and not recorded in the input history (which ShaDa
  saves to disk). It goes to the keyring when one is available and you choose so (stored
  under `service abcql / account <name>-db-password` and referenced with a `secret = { ... }`
  block), or percent-encoded into the DSN in the file. A DSN typed with an inline password is
  removed from the input history, and can still be moved to the keyring
- `:AbcqlDatasourceUpdate [name]` - Edit a datasource that lives in a config file: a menu lets
  you change the DSN (pre-filled without its password, which is kept), the password (in the DSN,
  removed, or moved to / taken back from the keyring), readonly, the confirm policy and the
  proxy, then `Save` rewrites just that entry in place. Menus show DSNs and proxies with the
  password masked
- `:AbcqlConfigInit` - Create a template `.abcql.lua` in the current directory
- `:AbcqlConfigInit user` - Create a template in the user config directory
- `:AbcqlDatasourceList` - Show all configured datasources with their source
- `:AbcqlDatasourceReload` - Reload datasources from config files (also rebuilds the tree)

### Plugin Options

Every `setup()` option, with its default and a one-line description, is listed in the
[lazy.nvim example](#using-lazynvim) under Installation. All of them are optional.

---

## Backend

Queries are executed by `abcql-backend`, a small Go binary in this repo (`backend/`) that connects to
the database directly via native drivers (`go-sql-driver/mysql`, and the pure-Go `modernc.org/sqlite`,
so no cgo or SQLite library is needed) — no `mysql`/`sqlite3` CLI dependency. It's built with:

```sh
make build
```

which compiles `bin/abcql-backend`. If you use lazy.nvim, add `build = "make build"` to the plugin spec
(see [Installation](#installation)) so it's built automatically on install and update.

The binary also works standalone, independent of Neovim:

```sh
echo '{"engine":"mysql","host":"127.0.0.1","port":3306,"user":"root","database":"shop","sql":"select 1"}' \
  | bin/abcql-backend exec
echo '{"engine":"sqlite","database":"/path/to/app.db","sql":"select 1"}' | bin/abcql-backend exec
```

Cells are strings, and a SQL NULL cell holds the text `"NULL"`. The response's `nulls` lists the
0-based `[row, col]` of every SQL NULL cell, which is what tells it apart from a text value
`'NULL'` (`select null, 'NULL'` answers `"rows":[["NULL","NULL"]]` with `"nulls":[[0,0]]`).

`abcql-backend analyze` is the SQL text analysis abcql.nvim runs before every query: it splits
`text` into statements and reports, for each, its position, first keyword, whether it writes,
changes the schema or implicitly commits, why it is dangerous (UPDATE/DELETE without WHERE,
TRUNCATE), what auto-LIMIT sends, and the tables it uses:

```sh
echo '{"text":"select * from t;\nupdate t set a = 1","cursor":{"line":2,"col":0},"auto_limit":100}' \
  | bin/abcql-backend analyze
```

Instead of `text` it takes pre-split `statements` (`[{text, start_line, start_col, end_line}]`).
`cursor` (1-indexed line, 0-based byte column) adds the 0-based `cursor_index` of the statement on
that line (or the next one), and `auto_limit` (`0` = off) is the LIMIT added to a plain SELECT.

`abcql-backend schema` introspects a database: the connection fields of an `exec` request plus an
`op` and its `target`, answered as `{"result": ...}`:

```sh
echo '{"engine":"sqlite","database":"/path/to/app.db","op":"columns","target":{"database":"main","table":"orders"}}' \
  | bin/abcql-backend schema
```

| `op` | `target` | `result` |
|---|---|---|
| `databases` | | `[{name, system, qualified}]` (MySQL: the connection's database and the system schemas) |
| `tables` | `database` | `[{name, type, qualified}]`, `type` `table` or `view` |
| `columns` | `database`, `table` | `[{name, type, qualified}]` |
| `constraints` | `database`, `table` | `{primary_key: [...], foreign_keys: [{column, ref_table, ref_column, constraint}]}` |
| `indexes` | `database`, `table` | `[{name, columns, unique}]` |
| `snapshot` | optional `databases` | `{databases, tables, columns, constraints, errors, loaded_at}` for every database |

`qualified` is the name quoted for the engine (`` `db`.`table` `` for MySQL, `"main"."t"` for
SQLite).

`abcql-backend export` formats results (the formats of [Exporting Query Results](#exporting-query-results)):
`{"format", "headers", "rows", "engine", "table", "key_columns", "typed_nulls"}` (rows of strings,
`null` for SQL NULL; without `typed_nulls: true` the text `"NULL"` is SQL NULL too, as `exec`
writes it; `engine` picks identifier and string quoting for `insert`/`update`; `key_columns` are
the 0-based `WHERE` columns of `update`) answers `{"lines", "extension", "charwise"}`, and
`{"op": "list"}` lists the formats with their description and file extension:

```sh
echo '{"format":"insert","headers":["id","name"],"rows":[["1","Ann"]],"engine":"mysql","table":"users"}' \
  | bin/abcql-backend export
```

`abcql-backend secret` reads and writes the keyring (the freedesktop Secret Service over D-Bus, see
[Linux Keyring Secrets](#linux-keyring-secrets)); items are identified by the attributes `service`
and `account`, like `secret-tool`'s:

| Request | Answer |
|---|---|
| `{"op": "available"}` | `{"available", "provider", "reason"}` (`reason` says why not) |
| `{"op": "lookup", "service", "account"}` | `{"secret"}`, without one trailing newline |
| `{"op": "store", "service", "account", "secret", "label"}` | `{"ok": true}`; replaces an item with the same attributes, `label` defaults to `abcql <account>` |

Every op takes an optional `provider` (`secret-tool` or `secret-service`) and `timeout_ms`
(default 20000, unlock prompt included). The secret to store is read from stdin with the request,
never from the command line:

```sh
echo '{"op":"lookup","service":"abcql","account":"prod-db-password"}' | bin/abcql-backend secret
```

`abcql-backend lsp` is the SQL language server (LSP over stdio, see
[SQL Language Features](#sql-language-features-built-in-lsp)). It reads its connection from the
file named by `ABCQL_CONNECTION_FILE` (an `exec`-style request without `sql`), which it deletes
while answering `initialize`. Besides the standard requests it answers `abcql/refreshSchema`,
`abcql/schemaStatus` and `abcql/follow`, and pushes `abcql/schemaLoaded`.

`bin/abcql-backend version` prints `abcql-backend X.Y.Z`; `version --json` prints
`{"version": "X.Y.Z", "commands": [...]}`, the subcommands this binary has. abcql.nvim runs it once
per Neovim session and refuses to use a binary from another release (`abcql-backend is <x>,
abcql.nvim is <y>: run "make build" in the plugin directory`); restart Neovim after rebuilding. A
binary built with plain `go build` reports `dev` and is accepted.

By default, abcql.nvim looks for `bin/abcql-backend` next to the plugin itself. To use a binary built
elsewhere, set `backend.path` in `setup()`:

```lua
require("abcql").setup({
  backend = {
    path = "/custom/path/to/abcql-backend",
    timeout_ms = 30000, -- default query timeout
  },
})
```

---

## Usage

### Commands

Every command is `Abcql<Subject><Action>`, so typing `:AbcqlDatasource` and pressing `<Tab>`
lists all datasource actions:

| Subject      | Commands                                                                                     |
|--------------|----------------------------------------------------------------------------------------------|
| `Ui`         | `AbcqlUiOpen`, `AbcqlUiClose`                                                                |
| `Results`    | `AbcqlResultsToggle`                                                                         |
| `Tree`       | `AbcqlTreeToggle`                                                                            |
| `Query`      | `AbcqlQueryRun`, `AbcqlQueryRunSelection`, `AbcqlQueryRunBuffer`, `AbcqlQueryCancel`         |
| `Session`    | `AbcqlTransactionCommit`, `AbcqlTransactionRollback`, `AbcqlSessionClose` (see [Persistent sessions](#persistent-sessions)) |
| `Datasource` | `AbcqlDatasourceAttach [name]`, `AbcqlDatasourceAdd [local\|user]`, `AbcqlDatasourceUpdate [name]`, `AbcqlDatasourceList`, `AbcqlDatasourceReload` |
| `History`    | `AbcqlHistoryPick`, `AbcqlHistoryBack`, `AbcqlHistoryForward`, `AbcqlHistoryInfo`, `AbcqlHistoryClear` |
| `Schema`     | `AbcqlSchemaRefresh`                                                                         |
| `Export`     | `AbcqlExport [format]`, `AbcqlExportCopy [format]`                                    |
| `Config`     | `AbcqlConfigInit [local\|user]`                                                              |

### Trying it Out

No database handy? The repository has two example databases:

- `examples/showcase.db`, a small SQLite file that needs no server: 150 tables to scroll through in
  the tree and a 30-column table for the results panel (`examples/showcase.sql`).
- `make test-db-up` starts a MySQL container and loads the generated `shop` database into it:
  50k customers, 200k orders, about 600k order lines and a 1M-row ledger (see `docker/README.md`).

```sh
cd examples
nvim queries.sql
```

Put the cursor on one of the sample queries and press `<leader>Se`. `examples/.abcql.lua` declares
`shop` as the default datasource (and each file names its datasource in a `-- abcql: <name>`
comment), so the datasource attaches itself, the UI opens, and the results appear below the editor.
`shop` uses a [persistent session](#persistent-sessions), which `examples/transactions.sql` walks
through. `shop_oneshot` is the same database with one connection per run
(`examples/batch_sessions.sql`), and `showcase` is the SQLite file. Both example databases come
from `backend/tools/exampledb`: `make example-db` regenerates the SQLite file, and
`make test-db-reset` rebuilds `shop`.

### Running Queries

| Action                                   | Command / mapping                                   |
|------------------------------------------|-----------------------------------------------------|
| Run the statement under the cursor       | `:AbcqlQueryRun` (`<leader>Se` in the example config) |
| Run the visual selection (one statement, or several as a batch) | `:AbcqlQueryRunSelection` (visual `<leader>Se`) |
| Run every statement in the buffer        | `:AbcqlQueryRunBuffer` (`<leader>SE`)                |
| Cancel the running query                 | `:AbcqlQueryCancel`, or `<C-c>` in the results panel     |
| Browse history                           | `:AbcqlHistoryPick` (`<leader>SH`)                      |

To run a selection from a mapping, leave visual mode first so the `'<`/`'>` marks the command reads
are set (otherwise it runs the previous selection):

```lua
vim.keymap.set("x", "<leader>Se", "<Esc><Cmd>AbcqlQueryRunSelection<CR>", { desc = "abcql execute selection" })
```

A selection holding several statements runs as one batch, like `:AbcqlQueryRunBuffer`: on one
connection, stopping at the first error, with every statement that ran marked green or red.

Statements are split on `;` with awareness of strings, backtick identifiers and `--`/`#`/`/* */`
comments, so several statements can share a line and a `;` inside a string does not split. When a
tree-sitter `sql` parser is installed it is used instead whenever it parses the buffer cleanly.

A confirmation float appears only for statements that write (INSERT/UPDATE/DELETE/DDL...) unless
`query.confirm` or the datasource's `confirm` flag says otherwise. `<CR>` runs, `q`/`<Esc>` cancels.
Running a whole buffer confirms once for the batch and stops at the first error.

Statements that affect every row of a table are always confirmed, whatever the `confirm` policy
(`never` included), with the reason in the float's title (e.g. `DELETE without WHERE affects every
row in orders`), and are flagged with a warning diagnostic while editing. That covers UPDATE/DELETE
with no top-level WHERE (a WHERE inside a subquery, CTE body, string or comment doesn't count; a
leading WITH is handled), a literal `WHERE 1`, `WHERE 1=1` or `WHERE TRUE`, and TRUNCATE. A LIMIT
without WHERE is still flagged, worded as `affects up to 5 arbitrary rows`. Multi-table statements
whose target has an inner join with `ON`/`USING` (`JOIN`, `INNER JOIN`, `STRAIGHT_JOIN`) are not
flagged, since the join already restricts the rows; comma, `CROSS`, `LEFT`/`RIGHT` joins and joins
without a condition still are. DROP is not flagged. In a buffer run, they are
listed (with their line numbers) in a single confirmation shown before anything runs, which
replaces the usual batch prompt; declining runs nothing. The readonly
guard still applies first. Turn it off with `query.lint_dangerous = false` or per datasource with
`lint_dangerous = false`.

While a query runs, a blue bar marks the statement in the sign column and the results winbar shows
`⟳ running 1.2s` with `<C-c> cancel`; the previous result stays on screen, dimmed, and the winbar
says what it is (`previous result · 10 rows · 2 min ago`). Cancelling kills the backend process
and records the attempt in history.

### Persistent sessions

By default every run opens its own connection, so a `BEGIN` or `SET @x = 1` is gone by the next
run (statements run together, as a selection or a buffer run, do share one connection). Opt in
with `query.session = "persistent"`, or per datasource with `session = "persistent"` (a datasource
`session` beats `query.session`; the default is `"oneshot"`, which changes nothing):

- **Per buffer.** Each SQL buffer gets its own `abcql-backend serve` process and one database
  connection, opened on its first run. Transactions, `SET @var`, `USE`, `autocommit` and temporary
  tables survive from one run to the next in that buffer. Buffers do not share sessions; the tree
  and completion keep using their own connections.
- **MySQL only.** A SQLite datasource in persistent mode is refused with an error (an open write
  transaction would lock the file for everything else).
- **Needs the `PROCESS` privilege.** Whether a transaction is open is read from the server
  (`information_schema.innodb_trx`), never guessed from the SQL text. Without the privilege the
  session is refused, and so is the run: abcql does not quietly fall back to one-shot. Grant it with
  `GRANT PROCESS ON *.* TO 'user'@'host'`.
- **Winbar.** The right of the editor winbar shows `session #<connection id>`, and `● TX open · 3
  rows modified` (in red, with `, N locked` when rows are locked) while a transaction is open, `autocommit off` after `SET autocommit = 0`, and the
  current database when `USE` moved it away from the datasource's. A bare `BEGIN` with nothing after
  it does not show yet: the server does not list a transaction until it has done something.
- **Commands.** `:AbcqlTransactionCommit` and `:AbcqlTransactionRollback` send COMMIT / ROLLBACK
  through the buffer's session; `:AbcqlSessionClose` ends it.
- **Implicit commits are confirmed.** MySQL silently commits an open transaction before `BEGIN` /
  `START TRANSACTION`, DDL (`CREATE`/`ALTER`/`DROP`/`RENAME`/`TRUNCATE`, except on temporary
  tables), `SET autocommit = 1`, `LOCK`/`UNLOCK TABLES` and account statements (`GRANT`, `REVOKE`).
  While the session has a transaction open, such a statement always gets the confirmation float
  (whatever `confirm` says; a buffer run lists it in its single up-front prompt), saying it
  implicitly COMMITs the transaction. Declining runs nothing.
- **Cancel and timeouts keep the session.** `<C-c>` / `:AbcqlQueryCancel` and `backend.timeout_ms`
  interrupt only the running statement (`KILL QUERY`); an open transaction stays open, and the error
  says so.
- **Foreign-key preview and `gf`.** With a transaction open, the `K` preview of a referenced row
  runs on the session, so it sees uncommitted rows.

It fails safe. abcql never commits on your behalf: the only COMMIT is one you send or choose.

- Closing the connection by any route makes the server roll the transaction back. This includes
  Neovim exiting, crashing or being `kill -9`ed (the pipe closes and the backend exits).
- Before a session with an open transaction goes away, you are asked **Commit / Rollback / Cancel**
  with **Rollback** as the default: when the buffer is deleted or wiped, before attaching another
  datasource to the buffer, on `:AbcqlDatasourceReload`, on `:AbcqlSessionClose`, and when quitting
  Neovim. (Where the action cannot be undone, such as quitting or deleting the buffer, there is no
  Cancel.)
- The session never reconnects. If the connection breaks (server `wait_timeout`, `KILL`, network
  drop, server restart) the error says the session was lost, that the server rolled the open
  transaction back, and that variables, `autocommit`, temporary tables and `USE` are gone. The
  statement is not re-run; the next run opens a fresh session.
- TCP keepalive is on, directly and through the SOCKS proxy.

### Results Panel

The results panel has two tabs, switched with `o`:

- **Result**: the result table, the affected-rows message (with each warning MySQL reported, and
  `● transaction open` while a persistent session has one), or the error: its message on one bold
  line, then `file:line:col` and the source line, with a `^` under the spot when the message says
  where (a syntax error's `near '…'`, an unknown column or table, an undeclared variable). The
  status chip carries the error code (`✗ Error 1327 (42000)`), and the error is also put on the
  editor line as a diagnostic.
- **Output**: the query log of this Neovim session, newest last. Each run lists every statement
  exactly as it was sent (including an added `LIMIT`) with its own outcome below it (`✓ 3 rows`,
  `✓ 1 row affected`, `✓ OK` for `COMMIT`/`SET`/DDL, `✗` and the error, `– not run` after a
  failure), under a header with the local time and its UTC offset (`2026-12-22 14:29:31+02:00`),
  datasource and persistent session. `<CR>` on a
  statement shows its result, `gd` jumps to it in the editor. It keeps the last 500 runs in
  memory; `:AbcqlOutputClear` empties it.

After a batch, the Result tab shows the failing statement's error, else the last result that is
a table or a write (not a trailing `COMMIT`), with a `≡ statement 2 of 3` chip.

Running a query, or moving through history, always shows the Result tab. The winbar shows the
tabs, the datasource/database, and the row count and duration, with a `g? keys` reminder on the
right (`g?` lists the results keys).

#### Vertical results

`x` switches the result between the grid (the default) and one block per record, like mysql's `\G`
or psql's `\x`:

```
  7 ──────────────────────────────────────────── 7 of 1,000
       emp_no  10007
    last_name  Zielinski
    hire_date  1989-02-10
  8 ───────────────────────────────────────────────────────
       emp_no  10008
```

The cursor stays on the same record and column. Vertical applies to the results that follow too
(the winbar says `☰ vertical`), until you press `x` again or close the UI. All the keys below work on
the field under the cursor, from anywhere on its line; `]r` / `[r` go to the same field of the next /
previous record. Long values wrap under the value column (up to 1,000 characters, `K` shows the
rest) and field names are cut at 30 columns. `ui.table_style`, `ui.cell_max_width` and
`ui.row_numbers` only affect the grid.

#### Row limits

A top-level `SELECT` (also `WITH ... SELECT` and a `UNION`) without a `LIMIT` of its own is sent
with `LIMIT n` appended, so the server stops after `n` rows. The SQL in your buffer and in history
stays as you wrote it; the results winbar shows `auto LIMIT` next to the row count when a limit was added
(highlighted when the result reached it, i.e. may be partial). The LIMIT is placed before a
trailing `;`/comment and before `FOR UPDATE`/`FOR SHARE`/`LOCK IN SHARE MODE`.

- `n` is the datasource's `auto_limit`, else `query.auto_limit`, else `query.max_rows` (1000 by
  default), so a single `max_rows` setting covers both unless you set them apart. `0`/`false`
  turns the auto-LIMIT off.
- A statement with its own top-level `LIMIT` (including `LIMIT n OFFSET m` and `LIMIT m, n`) is
  never changed or capped: `SELECT * FROM titles LIMIT 1000000` returns up to a million rows.
  Writing a LIMIT is also how to get more rows than the default for one query.
- A `LIMIT` inside a subquery, derived table, CTE body or parenthesised UNION branch doesn't count.
- Everything else (SHOW, EXPLAIN, CALL, `SELECT ... INTO`, a selection holding several statements,
  anything that isn't clearly a plain SELECT) is sent unchanged and capped by `query.max_rows`
  instead; the winbar then reads `showing first 1,000 rows (max_rows limit)` when the cap was hit.

| Key             | Action                                                |
|-----------------|-------------------------------------------------------|
| `o`             | Switch between the Result and Output tabs             |
| `x`             | Switch between the grid and vertical results (one line per field) |
| `K` / `<CR>`    | Open the full cell value in a float sized to it (`y` yanks it, `gf` follows the key) |
| `yc` / `yr` / `yC` | Yank the cell / row / column under the cursor: asks for an export format (same as `:AbcqlExportCopy`) and copies it to the clipboard |
| `<Tab>` / `<S-Tab>` | Move to the next / previous cell                  |
| `]r` / `[r`     | Same column in the next / previous row or record (takes a count) |
| `gf`            | Follow the foreign key of the cell (show the referenced row) |
| `s`             | Sort by the column under the cursor (asc → desc → off) |
| `=` / `!`       | Keep / drop rows equal to the cell under the cursor   |
| `f`             | Filter rows by text (`text` any column, `col:text` one column) |
| `F` / `X`       | Remove the last filter / clear all filters and the sort |
| `<C-o>` / `<C-i>`, `[h` / `]h` | Older / newer entry in query history   |
| `<C-c>`         | Cancel the running query                              |
| `gd`            | Go to the statement in the editor (for an error, where it points; in Output, the one under the cursor) |
| `<CR>` (Output) | Show the result of the statement under the cursor     |
| `g?`            | Show this list of keys in a float                     |

Sorting and filtering work on the loaded rows only, without re-running the query; on a partial
result (`auto LIMIT` / `max_rows` in the winbar) they don't see the rows that weren't fetched.
Text filters are case-insensitive substrings; numeric columns sort as numbers, NULLs first when
ascending. Only SQL NULL is a NULL: a text value `'NULL'` is shown as plain text (without the NULL
highlight), sorts and filters as text, and is exported and followed (`gf`) as the string it is. Filters combine with AND. Each one is a chip in the results winbar (`≈ name = 'a'`), after the
status chip (`✓ 12/1,000`: rows shown / rows loaded), and the sort is one too (`▲ total`); the
header puts `≈` in front of a filtered column and colours the sorted one. Under a filtered table a
dim line says how many rows are hidden, and that `F` / `X` undo it.
A new result, or moving through history, starts unsorted and unfiltered. Export and the cell keys
(`K`, `yc`, `yr`, `yC`) act on what is shown.

`gf` on a foreign-key cell runs `SELECT * FROM <referenced table> WHERE <referenced column> =
<value>` as a new query, so it lands in history and `<C-o>` goes back. The key is looked up in the
schema cache (the one completion uses) among the tables the result's query reads, by column name:
a column renamed with `AS` or computed by an expression isn't recognised. A composite key needs all
of its columns in the result. When the column belongs to several keys (a join), you pick one.

### Datasource Tree

`:AbcqlTreeToggle` (`<leader>ST`) opens the explorer to the right of the editor. It expands the
datasource attached to the editor buffer (and the database from its DSN) automatically. Its winbar
names the panel, with a `g? keys` reminder on the right.

| Key          | Action                                                     |
|--------------|------------------------------------------------------------|
| `<CR>`       | Expand / collapse (children load lazily)                   |
| `l` / `h`    | Expand (on an expanded node: go to its first child) / collapse (on a collapsed node: go to its parent) |
| `f`          | Jump to a loaded table via `vim.ui.select`                 |
| `K`          | Show the table's structure in a float, like `K` on a table name in the editor: columns with their types and keys, then its indexes (on a column: its type and keys) |
| `y`          | Yank the qualified, escaped name (db.table, backticked)     |
| `i`          | Insert that name at the cursor in the editor               |
| `b`          | Browse the table (`SELECT * ... LIMIT 1000`); `<leader>Se` does the same |
| `R`          | Reload the node from the database (picks up new tables)    |
| `r`          | Redraw                                                     |
| `g?`         | Show this list of keys in a float                          |

A node whose children are being fetched shows `loading...` until they arrive; pressing `<CR>` or `l`
on it again meanwhile does nothing.

`K` reads the structure from the database each time, so it works without the language server and
shows changes made since the node was expanded. It works on a table and on anything under it (its
keys, indexes and their folders); on a column it describes the column.

Metadata is right-aligned in one dim column: once a node's children are loaded, how many there are
(`9 tables`; a table counts its columns), a column's type, `view` for a view, a datasource's engine.
Counting never queries the database. A table's keys and indexes sit in one `keys & indexes` node
under its columns (`1 · 2`: keys · indexes).

A datasource's line uses its `highlight` color, `●` marks the one attached to the editor buffer
(`○` the others) and a readonly one gets an `RO` badge. Under it, the database the buffer's queries
run in is marked the same way (accent color, `●` before its count): the DSN's database, or the one a
persistent session's `USE` switched to. Views get their own icon (`~` with ASCII icons), so they stand apart from tables. Set
`ui = { icons = false }` if you do not use a Nerd Font.

### Query History

Every execution (success, error or cancellation) is stored under `stdpath("data")/abcql/query_history`
(last 100 entries, with every row of their result), as plaintext JSON in a `0700` directory with
`0600` files. An entry takes about as much disk as its rows as JSON (roughly 4.5 MB for 50,000 rows of
six short columns). Result rows can hold production data, and large results take space: set
`history_rows = false` on a datasource (or `query.history_rows = false` for all of them) to save only
the SQL and its outcome (row count, duration, error) without the rows; such an entry shows "Rows not
saved in history" when replayed.
`:AbcqlHistoryPick` opens a picker over recent entries (status, time, datasource and the start of
the query); with a `vim.ui.select` that supports previews (`preview_item`, Neovim 0.12.2+, e.g.
fzf-lua) the preview shows the whole query, where and when it ran, and its outcome or error. For the
chosen entry you can re-run it on its original datasource, insert it below the cursor, or show the
stored result. `:AbcqlHistoryBack` / `:AbcqlHistoryForward` (or `<C-o>` / `<C-i>` in the results
panel) step through entries in place, with the query shown above the result. `:AbcqlHistoryClear`
and `:AbcqlHistoryInfo` are also available.

### Healthcheck

Run Neovim's built-in healthcheck for abcql:

```vim
:checkhealth abcql
```

It validates:

- The `abcql-backend` binary is present, runnable, and built from the same version as the plugin
- Optional tree-sitter `sql` parser (used for statement boundaries when present)
- Datasource config structure
- Keyring availability (Secret Service), secret configuration and lookup when `secret` refs are configured

### SQL Language Features (built-in LSP)

As soon as a datasource is attached to a buffer, `abcql.nvim` starts its SQL language server,
`abcql-backend lsp` (part of the backend binary, nothing else to install), with Neovim's built-in
LSP client, so the usual LSP mappings and plugins (blink/cmp, `K`, `gO`, code actions, symbol
pickers) work in SQL files. It runs as a separate process, one per datasource, shared by every
buffer attached to it: schema loading, completion and diagnostics never block the editor, and it
shows up in `:LspInfo` / `:checkhealth vim.lsp` as `abcql-lsp`. The connection password is handed
to it in a private file it deletes on startup, never in LSP messages, so it stays out of the LSP
log. Context is derived from the statement under the cursor, so multi-line SELECT lists, aliases
declared after the cursor and files with many statements all behave.

| Feature | What you get |
|---|---|
| Completion | Databases after `USE`; tables after `FROM`/`JOIN`/`INTO`/`UPDATE` (comma lists too); columns of the statement's tables after `SELECT`/`WHERE`/`ON`/`SET`/`ORDER BY`..., `alias.` and `table.` qualified; keywords always, ranked last |
| INSERT snippets | After `INSERT INTO`, each table also offers a `(columns) VALUES (…)` snippet with one tab stop per column |
| Join suggestions | After `ON`, conditions between the joined table and the others in the statement: foreign keys first (`de.emp_no = e.emp_no`, composite keys joined with `AND`), then columns sharing name and type. After `JOIN`, tables linked by a foreign key to the statement's tables come first as `dept_emp de ON de.emp_no = e.emp_no` snippets with an editable alias |
| Hover (`K`) | A table shows its columns, types, primary key and foreign keys; a column shows its type, table and key info |
| Document symbols (`gO`, symbol pickers) | One symbol per statement, named by its first keyword and tables |
| Workspace symbols (`vim.lsp.buf.workspace_symbol`) | Fuzzy lookup of tables and columns of the datasource |
| Code actions | Run this statement, browse the table under the cursor, expand `SELECT *` to the column list, insert an INSERT template for the table under the cursor |
| Diagnostics | Tables that do not exist in the datasource are flagged as warnings (CTE names and `CREATE` statements are ignored), as are UPDATE/DELETE without WHERE and TRUNCATE (see `query.lint_dangerous`) |

The schema is loaded in the background when the server starts and shared by every buffer attached
to the datasource; until it is loaded, completion offers keywords only. `:AbcqlSchemaRefresh`
reloads it (or starts the server when it isn't running), and a successful
`CREATE`/`ALTER`/`DROP`/`RENAME` run through abcql reloads it automatically. A load that fails, or
fails for some databases, is reported once. Table lookups are case-insensitive.

#### LSP Commands

- `:AbcqlSchemaRefresh` - Reload schema cache for the current buffer's datasource

### Exporting Query Results

After executing a query and viewing results, you can export them to various formats:

#### User Commands

- `:AbcqlExport [format]` - Export current results to a file (then asks whether to open it in the editor); `format` is any registered export format (`csv`, `tsv`, `json`, `values`, `rows`, `markdown`, `insert`, `update`). Without a `format`, a picker lists the available ones

- `:AbcqlExportCopy [format]` - Copy current results to the clipboard (`+` and unnamed registers) instead of a file; `format` is any registered export format; without one, a picker asks for it

Files are saved to your current working directory with auto-generated names like `query_YYYYMMDD_HHMMSS.csv`.

#### Export Format Details

**CSV (Comma-Separated Values)**
- RFC 4180 compliant
- Fields containing commas, quotes, or newlines are automatically wrapped in double quotes
- Internal quotes are escaped by doubling them

**TSV (Tab-Separated Values)**
- Tab-separated fields
- Tabs and newlines in values are replaced with spaces
- No quoting required

**Values (column as a list)**
- One column, as a single comma-separated line for pasting into `IN (...)`, e.g. `1, 2, 3` or `'a', 'it''s'`
- Meant for a single column: yank it with `yC` and pick `values`. Applied to a row or the whole result it lists every value
- Numbers are left bare when every value is numeric (no leading zeros), otherwise all values are quoted as string literals for the datasource's engine (like `insert`; MySQL also doubles backslashes)
- NULLs are skipped; honors the current sort/filter
- Copied inline (charwise), so it pastes in the middle of a line

**Rows (one value per line)**
- Every value on its own line, unquoted; a column becomes a plain list, a row or the whole result is flattened row by row
- NULLs are skipped, newlines inside a value become spaces; honors the current sort/filter

**Markdown (table)**
- A GitHub-flavored pipe table with a header row, padded to align, for pasting into PRs, issues and chat; files are written as `.md`
- `|` in a value is escaped, line breaks become `<br>`; NULLs are shown as `NULL`; honors the current sort/filter

**Insert (INSERT statement)**
- One multi-row `INSERT INTO t (cols) VALUES (...), (...);` built from the result's column headers and rows
- The table is taken from the query when it reads exactly one table; for joins, subqueries or anything unclear it writes a `<table>` placeholder to fill in, e.g. to load joined data into a new table
- Numbers and BLOB hex (`0xCAFE`) are left bare, NULLs become `NULL`, everything else is a quoted string (leading zeros are kept). Identifiers are escaped for the datasource's engine
- Files are written as `.sql`
- Headers are used as column names, so alias computed columns (`SELECT a + b AS total`) to match the target table; honors the current sort/filter

**Update (UPDATE statements)**
- One `UPDATE t SET col = value, ... WHERE key = value;` per row; you are asked which result columns form the `WHERE` condition, and those columns are left out of `SET`
- Columns are picked one at a time (the picker shows what is picked so far; choose `[Done]` to finish) and joined with `AND`, e.g. `WHERE a = 1 AND b = 2`; once only one column is left to update, the picker stops. Cancelling the picker cancels the export
- The table is taken from the query when it reads exactly one table, otherwise a `<table>` placeholder is written (same as `insert`); a NULL key becomes `IS NULL`
- Values are quoted like in `insert`; files are written as `.sql`; honors the current sort/filter. Needs at least one column left to set

**JSON**
- Array of objects, keys in column order, indented by two spaces
- Values are strings, as shown, and SQL NULL is `null` (a text value `'NULL'` stays the string `"NULL"`); special characters (and odd column names) are escaped, so the file is always valid JSON
- A column name that repeats (a join) appears once, with the last such column's value
