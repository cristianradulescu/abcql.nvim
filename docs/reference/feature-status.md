# Feature status

What is implemented, as of version **2.1.0** plus the changes under `[Unreleased]` in the
[changelog](https://github.com/cristianradulescu/abcql.nvim/blob/main/CHANGELOG.md). Keep this page
up to date when a feature lands, changes scope or is dropped.

**Legend:** ✅ implemented · 🟡 partial / with limits · ⏸️ postponed · ❌ not implemented

## Engines and connections

| Feature | Status | Notes |
|---|---|---|
| MySQL | ✅ | `go-sql-driver/mysql`. TLS `preferred` by default |
| SQLite | ✅ | Pure-Go `modernc.org/sqlite`, no cgo. Existing files only |
| PostgreSQL, other engines | ❌ | See [Adding a database engine](/development/adding-an-engine) |
| SOCKS5 proxy | ✅ | Dialed natively by the backend |
| SSH tunnel built in | ❌ | Use `ssh -D` together with the SOCKS5 proxy |
| `${VAR}` expansion in DSN / proxy | ✅ | |
| Linux keyring (Secret Service) | ✅ | Pure-Go D-Bus client |
| macOS Keychain | ⏸️ | Postponed: the project targets Linux for now |
| Windows | ❌ | Not targeted |

## Configuration

| Feature | Status | Notes |
|---|---|---|
| `setup()` / user file / project file layering | ✅ | Project wins |
| Interactive add / update of datasources | ✅ | Edits the file in place, keeping comments |
| Per-datasource safety flags | ✅ | `readonly`, `confirm`, `highlight`, `auto_limit`, `lint_dangerous`, `session`, `history_rows` |
| Per-file datasource comment | ✅ | `-- abcql: <name>` |

## Running SQL

| Feature | Status | Notes |
|---|---|---|
| Cursor / selection / buffer runs | ✅ | Batches share one connection |
| Tree-sitter statement boundaries | ✅ | Optional, falls back to the backend scanner |
| Confirmation policy | ✅ | `always` / `writes` / `never` |
| Dangerous-statement lint | ✅ | Conservative. DROP is not flagged |
| Auto-LIMIT / `max_rows` cap | ✅ | |
| Cancel | 🟡 | One-shot: kills the process, the server may finish the statement. Sessions: `KILL QUERY` |
| Persistent sessions | 🟡 | MySQL only, needs `PROCESS`, never reconnects (by design) |
| Server-side pagination (fetch more rows) | ❌ | Write a `LIMIT … OFFSET …` |
| Query parameters / bind variables | ❌ | |
| Multiple result sets from one statement | ❌ | |

## Results

| Feature | Status | Notes |
|---|---|---|
| Table with type highlighting, row numbers, sticky header | ✅ | `minimal` / `boxed` styles |
| Vertical results, one line per field (`x`) | ✅ | Switched by key; no setting for the default and no automatic mode |
| Primary / foreign key marks in the results header | ❌ | The tree and `K` show them |
| Result / Output tabs | ✅ | Output is the session's query log: every statement with its own outcome |
| Error location (`file:line:col`, caret, editor diagnostic, `gd`) | 🟡 | Exact spot only when the message names one: MySQL's `near '…'`, or a name occurring once in the statement |
| Write warnings | 🟡 | MySQL (`SHOW WARNINGS` after writes, first 100); not for reads, none on SQLite |
| Cell popup, yank cell / row / column | ✅ | |
| Client-side sort and filter | ✅ | Loaded rows only |
| Follow foreign keys (`gf`), FK preview in `K` | ✅ | Needs the schema cache. Matches columns by name |
| Editing cells in the grid | ❌ | Export as `update` instead |
| Several layouts or tabs at once | ❌ | One layout per Neovim instance |

## Schema and language features

| Feature | Status | Notes |
|---|---|---|
| Datasource tree with lazy loading | ✅ | |
| Table / column describe (`K`) | ✅ | Tree and LSP hover |
| Completion, join suggestions, INSERT snippets | ✅ | |
| Diagnostics: unknown tables, dangerous statements | ✅ | |
| Code actions: run, browse, expand `*`, INSERT template | ✅ | |
| Document / workspace symbols | ✅ | |
| Formatting | ❌ | |
| Rename / references | ❌ | |

## History and export

| Feature | Status | Notes |
|---|---|---|
| History of every run, with all rows | ✅ | Newest 100 entries. `history_rows = false` to omit rows |
| History picker with preview | ✅ | Preview needs `preview_item` support (Neovim 0.12.2+) |
| Export to csv, tsv, json, markdown, values, rows, insert, update | ✅ | File or clipboard |
| Export the full result beyond the loaded rows | ❌ | Exports what was fetched |

## Tooling

| Feature | Status | Notes |
|---|---|---|
| `:checkhealth abcql` | ✅ | |
| Version handshake between plugin and backend | ✅ | |
| Lua and Go test suites | ✅ | `make test` |
| Continuous integration | ❌ | Verified by hand: `make check && make test` |
| Prebuilt backend binaries | ❌ | Built locally with `make build` |
