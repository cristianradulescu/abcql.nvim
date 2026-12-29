# Lua plugin

## Entry points

| File | Runs | Does |
|---|---|---|
| `plugin/abcql.lua` | At startup (guarded by `vim.g.loaded_abcql`) | Registers every `:Abcql*` command. Modules are `require`d lazily inside the command callbacks |
| `lua/abcql/init.lua` | `require("abcql").setup(opts)` | Hands `opts` to `abcql.config.setup`, which merges the config layers and registers the datasources (`Database.setup`) |
| `ftplugin/sql.lua` | Every `sql` buffer | `commentstring`, SQL highlights, the initial winbar |

## Module map

```mermaid
flowchart TB
  subgraph Entry
    init["abcql (init)"]
    plugin["plugin/abcql.lua"]
  end
  subgraph Config
    config["abcql.config<br/>(metatable proxy)"]
    loader["config.loader"]
    editor["config.editor"]
  end
  subgraph DB["Datasources & queries"]
    database["abcql.db<br/>buffer → datasource"]
    registry["db.connection.registry"]
    dsn["db.connection.dsn"]
    adapter["db.adapter.base<br/>mysql · sqlite"]
    query["db.query"]
    analysis["db.analysis"]
    stmts["db.statements<br/>(tree-sitter split)"]
    limit["db.limit"]
    session["db.session"]
    follow["db.follow"]
    nulls["db.nulls"]
  end
  subgraph Backend
    bk["abcql.backend<br/>call · call_sync · invoke"]
    bks["backend.session"]
  end
  subgraph UI
    ui["abcql.ui"]
    view["ui.view"]
    tree["ui.tree"]
    status["ui.status"]
    vertical["ui.vertical"]
    sticky["ui.sticky_header"]
    hl["ui.highlights"]
  end
  hist["abcql.history<br/>+ storage"]
  exp["abcql.export<br/>+ registry"]
  lsp["abcql.lsp"]
  secret["abcql.secret"]
  fs["abcql.fs"]

  init --> config & database
  plugin --> query & ui & database & hist & exp & editor
  database --> loader --> config
  database --> registry --> dsn
  registry --> adapter
  database --> lsp
  query --> analysis --> bk
  query --> stmts & limit & session & ui & hist
  session --> bks
  adapter --> secret --> bk
  adapter --> bk
  ui --> view & vertical & tree & status & sticky & hl
  ui --> follow --> lsp
  exp --> bk
  hist --> fs
  loader --> fs
  editor --> loader & secret
```

## Modules

### Configuration

| Module | Responsibility |
|---|---|
| `abcql.config` | A metatable proxy (`__index` into an internal table) exposing `ui`, `query`, `backend`. Read fields through the module, never keep a reference to the table behind it. Modules read it with local fallbacks so they work when `setup()` was never called (tests) |
| `abcql.config.loader` | Merges `setup()` → user file → `.abcql.lua`, tags each datasource with `source` / `source_path`, expands `${VAR}`. Edits files textually (`add_datasource_to_file`, `update_datasource_in_file` with a brace-matching Lua lexer) |
| `abcql.config.editor` | The `:AbcqlDatasourceAdd` / `Update` prompt flows, the keyring step, `read_secret` (`inputsecret()`) |

### Datasources and queries

| Module | Responsibility |
|---|---|
| `abcql.db` (`Database`) | `buffer_datasources` (`bufnr → Datasource`), `attach_datasource` (LSP, winbar, `User AbcqlDatasourceAttached`), `ensure_datasource` (lazy resolution), `attach_on_open` |
| `db.connection.dsn` | DSN parsing (`split_userinfo`, percent-decoding, `mask`, `strip_password`), SQLite file schemes |
| `db.connection.registry` | Adapter registration per scheme, `register_datasource` |
| `db.adapter.base` | `build_backend_request` (connection fields + `ENGINE`), `resolve_password` (keyring on first use), `execute_async` / `execute_sync`, `schema(op, target, cb)` |
| `db.adapter.mysql` / `sqlite` | `ENGINE` constant. SQLite overrides request building (sends the path as `database`) |
| `db.query` | The orchestrator: entry points, readonly / confirm / dangerous / implicit-commit policy, `run`, `run_batch`, `execute_batch`, `cancel`, `after_schema_change` |
| `db.analysis` | Wrapper over `abcql-backend analyze` (`run`, `statement`, `with_limit`, `tables`), with a 2 s timeout |
| `db.statements` | `split_treesitter` only. There's no Lua SQL scanner |
| `db.limit` | Resolves the auto-LIMIT `n` (datasource > `query.auto_limit` > `query.max_rows`) |
| `db.session` | `bufnr → session` and its policy: `mode`, `refusal`, `ensure`, `exec`, winbar segment, `finish_transaction`, `close` / `close_all` with the Commit / Rollback / Cancel prompt |
| `db.follow` | `gf` and the `K` FK preview, through the language server's `abcql/follow` |
| `db.nulls` | Typed NULLs: `apply` (from `nulls`), `is_null`, `text`, `ensure` (legacy results) |

### Backend glue

| Module | Responsibility |
|---|---|
| `abcql.backend` | `call(command, request, cb, timeout?)`, `call_sync`, `invoke` / `invoke_sync` (= `exec`), `parse_result`, `command_path`, `ensure_compatible` (version handshake, cached per session) |
| `backend.session` | One `serve` process: line framing, id matching, `exec`, `exec_sync`, `cancel`, `close`. `Session.start` is the seam specs replace |

### UI

| Module | Responsibility |
|---|---|
| `abcql.ui` | The single layout `state`, `open` / `close` / toggles, `display`, `set_running`, results keymaps (`RESULTS_KEYMAPS`), tabs, history navigation, cell motions |
| `ui.view` | Pure: turns `{sort, filters}` into row indices. Never mutates the result |
| `ui.tree` | The datasource tree: node cache, lazy loading, `describe`, `TREE_KEYMAPS` |
| `ui.status` | Run markers (sign or line) for the last run |
| `ui.vertical` | The vertical view: a result's lines, their highlights, and which record and field a line is |
| `ui.sticky_header` | A float that shows the header row (or a vertical result's record line) once it scrolls out of view |
| `ui.format` | Grid layouts (minimal / boxed) |
| `ui.highlights` | Group definitions and the extmark helper `highlights.add` |

### Other

| Module | Responsibility |
|---|---|
| `abcql.lsp` | Starts / reuses / stops `abcql-lsp` clients, the credentials handover, code-action commands, `refresh_schema`, `request` |
| `abcql.history` / `history.storage` | Save, navigation, picker / async atomic writes, pending map, prune, flush |
| `abcql.export` / `export.registry` | Export flow (pickers, slicing, file / clipboard) / format list from the backend |
| `abcql.secret` | `validate`, `available`, `lookup`, `store` over `abcql-backend secret` |
| `abcql.fs` | `write_private` (temp file, `0600`, fsync, rename), `write_private_async`, `ensure_private_dir` (`0700`) |
| `abcql.health` | `:checkhealth abcql` |
| `abcql.sql_highlight` | Keyword highlighting in SQL buffers through extmarks (used by `ftplugin/sql.lua`) |

## Conventions

- **Highlighting goes through extmarks** (`highlights.add`). `nvim_buf_add_highlight` and
  `nvim_buf_set_option` are not used.
- **SQL NULL is `vim.NIL`** once a response is mapped. Use `Nulls.is_null` / `Nulls.text`, never
  compare with `"NULL"`.
- **Keys are declared once** in `RESULTS_KEYMAPS` / `TREE_KEYMAPS`, which both bind them and build
  the `g?` legend.
- **Errors never include a DSN.**
- Style: 2-space indent, double quotes, always-parenthesized calls, 120 columns (`stylua`), checked
  by `luacheck`.
