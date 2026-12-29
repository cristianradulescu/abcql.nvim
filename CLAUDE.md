# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

`abcql.nvim` is a Neovim plugin (Lua, requires Neovim >= 0.11.0) implementing a DataGrip/DBeaver-style
database client inside the editor: connection management, a query editor + results UI, schema tree,
SQL completion via a language server (`abcql-backend lsp`), and result export. Queries are executed by `abcql-backend`, a Go
binary in `backend/` (own Go module) built via `make build` — it talks to the database (MySQL or a
SQLite file) directly via a native driver and is usable standalone, independent of Neovim.

## Commands

```bash
make build          # go build backend/ -> bin/abcql-backend (gitignored), stamped with the version
make version        # print the release version (lua/abcql/version.lua)
make lint           # lint-backend (gofmt -l + go vet on backend/) + luacheck lua/ tests/
make format         # stylua --check . (verify formatting)
make format-fix     # stylua . (apply formatting)
make check          # lint + format
make test           # test-backend (go test ./backend/...) + the Lua test suite below
make docs-dev       # VitePress dev server for docs/ (runs npm install in docs/ first)
make docs-build     # build docs/ into docs/.vitepress/dist (fails on dead links)
```

`docs/` is a VitePress site (own `package.json`; Mermaid diagrams via `vitepress-plugin-mermaid`):
`guide/` and `reference/` for users, `architecture/`, `processes/` and `development/` for
contributors. A user-visible change updates the matching docs page along with `README.md`, and
`docs/reference/feature-status.md` when a capability is added, removed or changes scope.

Rebuild `bin/abcql-backend` (`make build`) after every change under `backend/` and after pulling: the
Lua side and the Go backend share a protocol and must match.

`bin/abcql-backend` must exist for anything that actually executes a query (the live-MySQL smoke test
below, or manual testing) — run `make build` first; the mocked Lua unit tests don't need it.

The Lua test suite runs via `PlenaryBustedDirectory` against `tests/minimal_init.lua` (auto-clones
`nvim-lua/plenary.nvim` to `/tmp/plenary.nvim` if missing, or set `PLENARY_DIR`), followed by
`tests/minimal_test.lua`, a headless smoke test against a real MySQL connection
(`mysql://dbuser:dbpassword@localhost:33060/shop`, executed through `abcql-backend`) — it needs
that server reachable (and the backend built) to pass.

`make test-db-up` starts that server (a `compose.yml` stack, see `docker/README.md`) and loads the
generated `shop` database into it (~2M rows: customers, orders, order_items, accounts, a 1M-row
ledger), granting `dbuser` `PROCESS` for persistent sessions; it is skipped when the stored
version is current (`make test-db-reset` forces a rebuild). `make test` doesn't start it; bring it
up first. Both example databases come from `backend/tools/exampledb` (fixed seed, deterministic):
`make example-db` regenerates the committed SQLite file `examples/showcase.db` (150 tables, 4
views, the 30-column `wide_everything`; capped at 512 KiB). Its test fails when the committed
file is stale, so regenerate it after changing the generator or bumping `modernc.org/sqlite`, and
bump `shopVersion` when the `shop` schema or data changes. `examples/.abcql.lua` (datasources
`shop` with a persistent session, `shop_oneshot`, and the read-only `showcase`; the SQLite path
resolves from `examples/` or the repo root) and the `examples/*.sql` files are ready for manual
testing — see "Trying it Out" in `README.md`.

To run a single spec file directly (keep the `minimal_init` option: without it plenary's child
Neovim loads the user's real config, including any language servers enabled there, and the
user's ShaDa file, which `minimal_init` turns off with `shadafile=NONE` since specs type into the
input history):

```bash
nvim --headless --noplugin -u tests/minimal_init.lua \
  -c "PlenaryBustedDirectory tests/abcql/db/adapter/mysql_spec.lua { minimal_init = 'tests/minimal_init.lua' }"
```

Specs live under `tests/abcql/` mirroring `lua/abcql/` (e.g. `lua/abcql/db/query.lua` ↔
`tests/abcql/db/query_spec.lua` — not all modules have specs yet, check before assuming one exists).
`tests/abcql/ui/init_spec.lua` exercises the real window layout headlessly (open/toggle/display), so
UI regressions such as a panel that can't be re-shown are caught without a database.
The Go backend is a separate module and doesn't follow this mirroring: its tests are plain
`backend/*_test.go` files run via `go test ./...` (`make test-backend`).

Style: 2-space indent, double quotes, always-parenthesized calls, `column_width = 120`,
`collapse_simple_statement = "Never"`, requires left unsorted (`.stylua.toml`; `lua/` and `tests/`
only, not `backend/`). `luacheck` (`.luacheckrc`): `std = "luajit"`, `vim` a read global,
`max_line_length = 999`, unused-arg warnings (rule 212) ignored, and a relaxed `busted` global set
for `tests/`. Go code is plain `gofmt` + `go vet` (`make lint-backend`), no other style config.

Test conventions: Lua specs reset the module cache between tests (`package.loaded["abcql.config"] =
nil`), replace `vim.notify` with a no-op in `before_each` and restore it in `after_each`, and use no
snapshot tests or fixture files. DB-facing modules (`abcql.backend`, the adapters) are tested by
stubbing `vim.system`, never by running the real binary; specs that go through `abcql.db.analysis`
use `tests/helpers/fake_analyze.lua` in place of `Backend.call_sync` (see its header). Go tests use
no mocking library.

There is no CI (no `.github/` workflows): verify by hand with `make check && make test`.

## Versioning and releases

Semantic Versioning, with one version for the plugin and `abcql-backend`, kept in
`lua/abcql/version.lua` (a single `return "X.Y.Z"` line: the Makefile's `VERSION` reads it with
`sed`, and `make build` passes it as `-ldflags "-X main.version=..."`). `require("abcql").version`
exposes it, and `:checkhealth abcql` (`Health.check_backend_binary`) warns when
`abcql-backend version` reports anything else (`dev` means a plain `go build`). Between releases
`main` keeps the last release's version, so the check catches a binary from another release, not one
from an older commit of the same release. The public interface (what only breaks in a major
release) is listed under "Versioning" in `README.md`; any other `abcql.*` module is internal.

Every user-visible change (feature, fix, changed default, removal) adds a line under
`## [Unreleased]` in `CHANGELOG.md` ([Keep a Changelog](https://keepachangelog.com/en/1.1.0/)
sections: Added/Changed/Deprecated/Removed/Fixed/Security), in the same commit as the change.
Refactors, docs-only and test-only changes don't. A breaking change says so and how to migrate.

Releasing `X.Y.Z` (the version changes only here):

1. In `CHANGELOG.md`, rename `## [Unreleased]` to `## [X.Y.Z] - YYYY-MM-DD`, add a new empty
   `## [Unreleased]` above it, and update the link references at the bottom (`[Unreleased]` compares
   `vX.Y.Z...HEAD`, `[X.Y.Z]` points at the tag).
2. Set `lua/abcql/version.lua` to `"X.Y.Z"`.
3. `make check && make test`, commit as `Release vX.Y.Z`, then `git tag -a vX.Y.Z -m "abcql.nvim X.Y.Z"`
   and push the commit and the tag.

## Architecture

Entry points: `lua/abcql/init.lua` (`setup()`), `plugin/abcql.lua` (registers every `:AbcqlXxx`
command at startup, guarded by `vim.g.loaded_abcql`) and `ftplugin/sql.lua` (runs for every `sql`
buffer: highlights, initial winbar).

### Go backend does the querying — no shelled-out DB CLI

`backend/` is a standalone Go module (`abcql-backend`) built via `make build` into `bin/abcql-backend`
(gitignored). It's spawned as a one-shot subprocess per operation — `lua/abcql/backend/init.lua`
(`Backend.invoke`/`invoke_sync`) runs it via `vim.system`, writing a JSON request to stdin
(`{engine, host, port, user, password, database, options, proxy, sql, timeout_ms}`) and reading a
single JSON response from stdout (`{query_type, headers, rows, row_count, affected_rows, matched_rows,
changed_rows, warnings, warning_list, duration_ms}` on success, `{error}` on failure, always valid JSON either way).
No daemon, no connection pooling — same shell-per-query shape as before, but the backend holds a real
`database/sql` + `go-sql-driver/mysql` connection instead of text-scraping the `mysql` CLI's output.
SOCKS5 proxying is dialed natively in Go (`backend/proxy.go`, `golang.org/x/net/proxy`) rather than
wrapping the process with `proxychains4`. NULL cells are serialized as the literal string `"NULL"`
(not JSON `null`, so older consumers keep working), and every statement's response carries `nulls`:
the 0-based `[row, col]` of each SQL NULL cell (`collectRows`; `omitzero` keeps it off batch
envelopes). Lua turns those cells into `vim.NIL` as soon as a response is mapped
(`to_query_result` → `abcql.db.nulls.apply`, which marks the result `typed_nulls = true`); from
then on SQL NULL is `vim.NIL` and the text `'NULL'` is an ordinary value. Use `Nulls.is_null` /
`Nulls.text` (never compare with `"NULL"`) in renderer, view, popup and follow code. A result that
isn't typed (history from before typed NULLs, a response without `nulls`) gets the old rule, every
`"NULL"` text is NULL, via `Nulls.ensure` in `Storage.read_entry` and `UI.display`.

`abcql.db.adapter.base:build_backend_request` builds that JSON request generically from `self.config`
(host/port/user/password/database/options/proxy — already parsed by
`abcql.db.connection.registry`; a keyring `secret` is resolved here, see below) plus the adapter's
`ENGINE` field; most adapters don't need to override it. It returns `request, nil` or `nil, err`
(the keyring lookup failed), and every caller (`execute_async`/`execute_sync`, `Query.run`'s
session path, `run_batch`, `Follow.preview`) turns `nil, err` into that query's error.
`abcql.db.query.execute_async`/`execute_sync` call `Backend.invoke`/`invoke_sync` and map
the JSON response straight onto `QueryResult` — there's no CLI-argv-building or tab-delimited-output
parsing left on the Lua side. Passwords travel over the subprocess's stdin pipe only, never argv or a
temp file. `buildDSN` (`backend/mysql.go`) adds `tls=preferred` unless the request's options name a
`tls` value (an explicit one, `tls=false` included, wins).

DSN userinfo follows one rule, in `abcql.db.connection.dsn.split_userinfo`: the authority runs to
the first `/`, the userinfo ends at its last `@`, the user at the first `:`. `parse_dsn`
percent-decodes user and password, `set_password` percent-encodes, and `strip_password`/`mask`
(used by the loader, the editor menus and `:AbcqlDatasourceList`) go through the same split.
Error messages never include the DSN.

The request also carries `max_rows` (from `query.max_rows`, default 1000); the backend stops
scanning after that many rows and sets `truncated: true`, which the results footer/winbar surface.
Auto-LIMIT is part of the backend's analysis (`sqltext.ApplyLimit`, reported as each analysed
statement's `limit = {status, sql}`; `abcql.db.limit` only resolves `n`): a plain top-level
SELECT / `WITH ... SELECT` / UNION without a LIMIT gets `LIMIT n` in the *sent* SQL, placed right
after the last real token — so before a trailing `;`/comment, and before a FOR UPDATE/FOR SHARE/
LOCK IN SHARE MODE clause and any comment in front of it (`n` = datasource `auto_limit` >
`query.auto_limit` > `query.max_rows`; `0`/`false` disables). Whenever the statement ends up with
a top-level LIMIT — the user's own or the added one — `max_rows` is sent as `0`, so an explicit
LIMIT is never lowered; `max_rows` only caps statements the rewrite leaves alone (SHOW, CALL,
SELECT ... INTO, anything not confidently a plain SELECT). Top-level detection reuses
`sqltext.SkipLiteral` (the quote/comment skipping shared with `sqltext.Scan`). The buffer
and history keep the original SQL; `results.auto_limit` drives the `auto LIMIT N` footer/winbar
hint.
A request may instead carry `statements: [{sql, max_rows}]` (it takes precedence over `sql`): the
backend (`runBatch` in `exec.go`) takes one `*sql.Conn` from the pool (`db.Conn`, not the pool itself) and
runs them in order on it, so a transaction, `SET @var`, `USE` or temporary table carries over from
one statement to the next. `timeout_ms` applies per statement, each statement has its own `max_rows`
(auto-LIMIT sends `0` for statements that carry a LIMIT), and it stops at the first error. The
response then has `results` (one single-statement-shaped response per statement that succeeded) and, on
failure, `error` plus the 0-based `failed_index` (exit status 1 but still valid JSON; `parse_result`
in `abcql.backend` returns such a response whole instead of as an error string). Nothing is ever
committed for the user: closing the connection when the process exits makes the server roll back an
open transaction. There is no daemon, so session state lives only for one batch.
`Backend.invoke` returns the `vim.system` handle so `abcql.db.query.cancel` can kill a running
query (reported back as the error string `Query cancelled`).

`invoke`/`invoke_sync` are `Backend.call("exec", ...)`/`call_sync`: `call(command, request,
callback)` and `call_sync(command, request, timeout_ms)` run any one-shot subcommand with the same
stdin-JSON/stdout-JSON contract and `parse_result` handling. On the Go side, `main.go`'s `run`
dispatches `exec`/`serve`/`version` explicitly and everything else through the `commands` registry
(`func(json.RawMessage) (any, error)`; `runCommand` does the `readRequest`/`writeJSON` I/O and
turns an error into `{"error"}` with exit status 1), so a new subcommand is one registry entry plus
one `Backend.call`. Engine-independent logic goes in packages under `backend/internal/` (see its
`doc.go`), not in `package main`. Before the first spawn, `Backend.command_path` runs the version
handshake (`Backend.ensure_compatible`): `abcql-backend version --json` (`{version, commands}`)
once per Neovim session; a binary from another release, or one without the requested command,
fails every `call` (and `Session.start`) with `abcql-backend is <x>, abcql.nvim is <y>: run "make
build" in the plugin directory`. The result is cached for the session (a rebuild needs a restart;
only a missing binary isn't cached), a binary without `--json` is read from its plain `version`
line (commands `exec`/`serve`/`version`), and a `dev` build is accepted with a one-time notice.
Specs that stub `vim.system` for one spawn also stub `Backend.ensure_compatible`.

Engine knowledge lives in `backend/internal/dialect`: per engine (`MySQL`, `SQLite`, picked by
`dialect.For(engine)`) `QuoteIdent`/`QuoteString`/`IsSystemDatabase` and introspection
(`Databases`, `Tables`, `Columns`, `AllColumns`, `Constraints`, `AllConstraints`, `Indexes`),
returning typed values (booleans, not `"NULL"` strings). Names are bound as query parameters,
never spliced into SQL (only SQLite's schema qualifier is `QuoteIdent`ed). The one-shot `schema`
command (`backend/schema.go`) takes an exec-style connection request plus `op` and `target` and
answers `{result}`: `databases` (`[{name, system, qualified}]`: MySQL lists only the connection's
database plus the system schemas), `tables` (`[{name, type, qualified}]`), `columns`
(`[{name, type, qualified}]`), `constraints` (`{primary_key, foreign_keys: [{column, ref_table,
ref_column, constraint}]}`), `indexes` (`[{name, columns, unique}]`) and `snapshot`
(`dialect.TakeSnapshot`: everything the LSP cache holds, from one pool, 4 databases at a time,
`errors` by database; the README's "Backend" section has the exact shapes).
`qualified` is the escaped name the tree uses: `db`, `db.table`, `table.column`. Introspection is
never row-capped; each op (each snapshot step) gets `timeout_ms`, so Lua calls it with no process
timeout (`Backend.call`'s 4th argument `false`). On the Lua side `Adapter:schema(op, target,
callback)` (`abcql.db.adapter.base`) builds the request with `build_backend_request` and calls
`Backend.call("schema", ...)`; an empty `target` is sent as `vim.empty_dict()` (an empty Lua table
encodes as `[]`). The Lua adapters hold no SQL and no quoting: they are `ENGINE` and request
building (SQLite's override). All SQL quoting is `dialect.QuoteIdent`/`QuoteString` (MySQL's also
doubles backslashes, so a value can't end its literal), shared by the language server's follow SQL
and the exports.

Adding a new database engine takes, in Go, a connection opener (`openDB` in `schema.go` and a
branch in `execRequest` in `backend/exec.go`), a `ColumnType -> columnKind` function and a
`dialect` implementation; and in Lua, an adapter with an `ENGINE` constant registered via
`connectionRegistry:register_adapter(scheme, AdapterClass)` in `abcql.db.Database.setup`, plus a
DSN scheme in `abcql.db.connection.dsn`. The backend is the only thing that opens a database
connection. `exec.go` holds the engine-independent part (`runSQL`: timeout, Exec-vs-Query, row
cap, cell formatting); an engine file (`mysql.go`, `sqlite.go`) opens the `*sql.DB`
(`openMySQL`/`openSQLite`) and supplies a `ColumnType -> columnKind` function telling the
formatter which columns are binary (hex `0x…`), BIT or DATE.

SQLite (`sqlite://<path>`, `abcql.db.adapter.sqlite`) is file-based: `abcql.db.connection.dsn`
special-cases schemes in `FILE_SCHEMES`, resolving the path (`~`, relative to cwd) into
`config.path` and setting `config.database = "main"` (the SQLite schema name) so the tree, LSP
cache and qualified names work unchanged; `SQLiteAdapter:build_backend_request` sends the path as
the request's `database`. Its dialect introspects with the `pragma_table_info`/`pragma_foreign_key_list`/
`pragma_index_list` table-valued functions. The backend refuses a missing file (SQLite would
silently create it), enables `foreign_keys`, and sets a busy timeout. `abcql.config.editor` skips
the password/keyring and proxy prompts for file DSNs.

### Persistent sessions (opt-in, per buffer, MySQL only)

`query.session = "persistent"` (datasource `session` flag beats it; default `"oneshot"`, which is
everything described above) keeps one `abcql-backend serve` process per SQL buffer. `serve`
(`backend/session.go`, `session_mysql.go`) reads the connection `Request` as the first stdin line
and replies with a `Response` carrying `session` (`{connection_id, database, autocommit,
in_transaction, rows_modified, rows_locked}`) or `error`; it opens, pins one `*sql.Conn`, reads
`CONNECTION_ID()` and probes `information_schema.innodb_trx` — error 1227 means no PROCESS
privilege and the session is refused. Then it reads newline-delimited `{id, op, ...}` requests
(`exec` with the same `statements` shape as a batch, `cancel`, `close`) and writes one `Response`
line per request with the same `id`; every exec reply (error ones too) carries a fresh `session`.
Transaction state comes only from the server, never from parsing SQL (`mysqlSession.State` waits
out innodb_trx's 100 ms cache first). The serve loop reads stdin while an exec runs: `cancel` and
`close` are heard, another `exec` gets "session busy". Statements run on a context with no deadline
(go-sql-driver closes the socket when a context ends): `timeout_ms` is a timer and `cancel` the op,
both sending `KILL QUERY` from a short-lived side connection, so the connection and an open
transaction survive (and the error says whether one is open). The session never reconnects: a broken
connection (or an unreadable state) replies `session_lost` and exits, and EOF on stdin exits too —
closing the connection is what makes the server roll back; nothing in the code ever COMMITs.
`runStatements` is shared with the one-shot batch.
A statement that would implicitly commit the open transaction (`implicit_commit` fact, `sqltext.ImplicitCommit`: first
keyword BEGIN/START/DDL/LOCK/GRANT..., `SET autocommit = 1`, not TEMPORARY tables) forces the
confirmation float like a dangerous one (`Query.implicit_commit`, skipped under `dangerous_confirmed`;
a buffer run lists it in the same up-front prompt).

Lua side: `abcql.backend.session` wraps one process (line framing in `feed`, id matching, `exec`/
`exec_sync`/`cancel`/`close`; `Session.start` is the seam specs replace), `abcql.db.session` keeps
`bufnr -> session` and owns the policy: `mode`/`refusal` (SQLite is refused), `ensure`/`exec`
(lazy open), the winbar segment, `finish_transaction` and `close`/`close_all`, which ask
Commit/Rollback/Cancel (`Sessions.confirm`, default Rollback) when `state.in_transaction`. They are
called on BufDelete/BufWipeout, VimLeavePre (no Cancel), `Database.attach_datasource` to another
datasource, and `config.reload_datasources`. `Query.run` (when `opts.bufnr` is given) and
`run_batch` go through `Query.execute_batch`, which picks the session or the one-shot backend after
every guard (readonly, confirm, dangerous, auto-LIMIT) has run; a refused session is shown as the
error, never a silent one-shot run. `Follow.preview` uses the session when a transaction is open so
it sees uncommitted rows.

### Layered config resolution

Datasources merge from three sources, later wins: `setup()` opts → `~/.config/nvim/abcql/datasources.lua`
(user) → `.abcql.lua` in cwd (local/project, highest priority). `abcql.config.loader` does the
merging and tags each datasource with `source`/`source_path` for `:AbcqlDatasourceList`. DSN and
proxy strings support `${VAR_NAME}` env expansion. Table-style datasources may also carry
`readonly`/`confirm`/`highlight`/`auto_limit`/`lint_dangerous`/`session`/`history_rows` flags, which travel through the loader
(`normalize_datasource`, `get_datasource_configs`, `format_datasource_entry`), `editor.read_entry`,
`Database.setup` and `registry:register_datasource(name, dsn, proxy, secret, opts)` onto the
`Datasource` object; each
config file (and `setup()`) may name a `default` datasource, same precedence. `setup()` also has
`ui` (panel sizes, icons, cell width) and `query` (confirm policy, `max_rows`, `auto_limit`,
`auto_attach`, `treesitter`, `lint_dangerous`, `session`, `history_rows`) sections; modules read them via
`require("abcql.config").ui/.query` with local fallbacks so they still work when config was never
set up (tests). `abcql.config` is a metatable proxy (`__index` into its internal table): read
fields through the module, never keep a reference to the table behind it. `history_rows = false` (datasource > `query.history_rows`, default true;
`History.rows_enabled`) makes `History.save` store the result with `rows = {}` and
`rows_omitted = true` (query, headers, counts and errors kept; the live result is not modified).
`:AbcqlDatasourceAdd` / `:AbcqlDatasourceUpdate` edit config files textually:
`loader.add_datasource_to_file` inserts an
entry right after the `datasources = {` line and `loader.update_datasource_in_file` replaces the
line range found by `find_datasource_entry`, which matches braces as Lua code (`lex_line` skips
short/long strings and line/long comments), so comments and sibling entries survive;
both re-trust the file for `vim.secure.read`. Config files are written with
`abcql.fs.write_private` (temp file in the same directory, `0600`, fsync, rename; a symlink's target
is replaced); history entries with `abcql.fs.write_private_async`, the same steps as libuv async
requests (see the query lifecycle). The history directory is made `0700` by
`abcql.fs.ensure_private_dir`. The prompt
flows live in `abcql.config.editor` (`add`/`update`), including the keyring step that calls
`abcql.secret.store` (the backend's `secret` command, password in the stdin request) and writes a `secret` reference plus a
password-less DSN instead of the credential. Passwords are read with `Editor.read_secret`
(`inputsecret()`, not in the input history; specs replace it), never `vim.ui.input`; a DSN typed
with an inline password is removed from the input history (`Editor.forget_input`). Only datasources
with a `source_path` (local/user file) are updatable; `setup()` datasources are not.

Passwords can also be deferred to a keyring lookup
(`secret = { service, account }` in a datasource; `provider` "secret-tool", the default, or
"secret-service", both the same) instead of embedding them in the DSN. Registration does not
look it up: the registry hands `secret` to the adapter, and `Adapter:resolve_password` (called by
`build_backend_request`) runs `abcql.secret.lookup` on first use, keeps the password on the adapter
for the session (a reload builds fresh adapters, so it is looked up again) and does not cache a
failure. `abcql.secret` (`validate`, `available`/`is_available`, `lookup`, `store`) is a thin
`Backend.call_sync("secret", ...)` wrapper with `timeout_ms = TIMEOUT_MS` (20 s, enforced by the
backend; the process timeout is derived from it). The one-shot `secret` command
(`backend/secret.go`, ops `available`/`lookup`/`store`) uses `backend/internal/keyring`, a pure-Go
freedesktop Secret Service client over D-Bus (`godbus/dbus/v5`, private session-bus connection,
never autolaunched): items are matched by exactly the attributes `service` and `account` like
`secret-tool`, stored in the `default` alias collection (created if missing) with replace and
label `abcql <account>`, over a `dh-ietf1024-sha256-aes128-cbc-pkcs7` session (shared secret
zero-padded to 128 bytes, HKDF-SHA256 → AES-128-CBC; `plain` only on `NotSupported`). Locked items
or collections go through `Unlock` and its prompt's `Completed` signal; a prompt still open at the
deadline is dismissed, and the error reads `keyring <op> timed out after 20s (...)`. A lookup drops
one trailing newline (old entries made with `echo pw | secret-tool store` keep working); empty is
an error. Its tests run a fake service on a private `dbus-daemon` (skipped without one);
`ABCQL_TEST_KEYRING=1` runs `TestLiveKeyring` against the session keyring. The SQLite adapter's
`resolve_password` returns nil.

### Language server (`abcql-backend lsp`)

The SQL language server is a real stdio process: `abcql-backend lsp` (`backend/lsp.go` +
`backend/internal/lsp`), LSP 3.17 with full document sync, one process per datasource. It answers
`initialize`/`shutdown`/`exit`, `textDocument/completion`, `hover`, `documentSymbol`,
`codeAction`, `workspace/symbol`, pushes `publishDiagnostics`, and three custom methods:
`abcql/refreshSchema` (request, replies `{status, error}` after the reload), `abcql/schemaStatus`
(`{status: loading|loaded|error, error, loaded_at}`; `loaded` with an `error` is a partial load)
and `abcql/follow` (below). It also pushes `abcql/schemaLoaded` (same shape as the status) after
every load. Positions use `utf-8` when the client offers it (Neovim does; byte columns, like
`sqltext`), else utf-16/utf-32 are converted (`encoding.toByte`/`fromByte`). The server keeps the
documents it is sent (`didOpen`/`didChange`/`didClose`), never reads Neovim buffers, and splits
them with `sqltext.Scan` only (no tree-sitter; the run path still uses it, so execution is
unaffected).

`abcql.lsp` (Lua) only starts/stops clients, attaches buffers, writes the credentials handover and
runs the code-action commands. `LSP.start` calls `vim.lsp.start({ name = "abcql-lsp", cmd = {
backend, "lsp" }, cmd_env = { ABCQL_CONNECTION_FILE = path }, init_options = { datasource,
engine, database, lint_dangerous }, settings = { datasource }, commands, handlers })`
(`Backend.command_path("lsp")` runs the version handshake first). There is one client per
datasource (`reuse_client` matches `settings.datasource`; a live client gets
`vim.lsp.buf_attach_client`); buffers attach and detach (`LSP.stop`, also on BufDelete), and the
client stops when its last buffer detaches. Credentials never go in LSP messages (the LSP log
records them at DEBUG) or the environment: `LSP.write_handover` writes the
`build_backend_request` connection fields (password included, no `sql`) with
`abcql.fs.write_private` to a file in `stdpath("run")/abcql` (`0700`, `ensure_private_dir`); the
server reads and deletes it while answering `initialize` (`connectionFromFile`; a missing file
fails `initialize`), and Lua deletes it when `vim.lsp.start` fails, when an existing client was
reused, and on the client's `on_exit`. The server keeps the request in memory and opens a fresh
pool for each snapshot (`dialect.TakeSnapshot`).

The schema loads in the background after `initialized` and is replaced as a whole on reload (a
reload keeps serving the previous cache; the latest load wins, every `refreshSchema` waiter gets
its result). Until the first load, completion offers keywords only and unknown tables aren't
reported. After each load every open document's diagnostics are republished, and Lua's
`abcql/schemaLoaded` handler notifies a failed (ERROR) or partial (WARN) load, so callers of
`LSP.refresh_schema(name, cb)` don't report load errors again. `:AbcqlSchemaRefresh` refreshes the
buffer's client, or starts one (which loads) when there is none; `Query.after_schema_change`
refreshes when the datasource has a client. `LSP.request(name, method, params, cb)` sends any
request to a datasource's client (`cb(err, result)`; "no language server is running for X" without
one).

Feature logic (`internal/lsp`, ported from the former Lua server with its spec cases as Go tests):
`document.statementAt` picks the statement under the cursor (on a shared line, the last one
starting at or before it; past a statement's `;` it isn't in it) and hands
`internal/sqlcontext` the statement text before the cursor (clause) and the whole statement
(aliases, tables). `sqlcontext.LastClause` picks the completion context from the closest clause
keyword before the cursor. Keywords are always offered, ranked after schema items via `sortText`
groups (`rankJoin` < `rankPrimary` < `rankSecondary` < `rankKeyword`). Join suggestions come from
`joinConditions` (foreign keys grouped by constraint name in either direction, then
same-name/same-type columns) applied to `sqlcontext.LastJoinedTable` after `ON`, or to every
FK-linked table after `JOIN` (`joinTableSuggestions`, alias from the table's initials,
de-duplicated against the statement). Diagnostics (unknown tables, skipping CTE names and
CREATE/RENAME statements; dangerous statements through `sqltext.Dangerous` unless
`lint_dangerous` is off, which works without the schema) are positioned from the statement text
(`textPosition`) and debounced per document (300 ms) on the server. Code actions carry `command`s
(`abcql.run` `{uri, line}`, `abcql.browse` `{sql, uri}`) that Neovim runs through the client's
`commands` (`abcql.run` → `Query.execute_at_line`), or `WorkspaceEdit`s (expand `*`, INSERT
template). `abcql/follow` takes `{query, database, headers, column (0-based), row, typed_nulls}`
(Lua sends `typed_nulls = true`: only a `null` cell is NULL, the text `"NULL"` is followed) and answers
`{targets: [{label, database, table, ref_database, ref_table, columns, ref_columns, col_indices,
sql | error}], schema_status}`: the FKs of the query's tables containing the column (a composite key
needs all its columns in the result), with the `SELECT` of the referenced row quoted by the
dialect (bare number for a numeric column, qualified when outside `init_options.database`), or
`error` for a NULL key.

### UI state machine

`abcql.ui` owns a single module-level `state` table (buffers/windows/visibility) for one editor +
results + optional datasource-tree layout — there's no multi-instance support. The results and tree
buffers use `bufhidden=hide` (not `wipe`) so toggling a panel off keeps its buffer; `UI.display`
calls `UI.show_results` to re-open a hidden results window rather than recreating the layout.
`winfixbuf` pins the results/tree windows to their buffers; a `BufEnter` autocmd guard redirects any
foreign buffer that lands there back to the editor window. `WinClosed` autocmds on the editor window
tear down the whole layout (editor is the anchor); closing results/tree only clears that panel's
state. Editor buffer ownership matters on `UI.close()`: buffers abcql created itself
(`editor_buf_owned`) get deleted, pre-existing user buffers are left alone. `abcql.ui.tree` and
`abcql.ui.init` have a circular dependency broken via `Tree.set_display_fn(...)` and
`Tree.set_redraw_fn(...)` (redraws while a node shows `loading...`), registered from `UI.open`.

Context lives in winbars, not notifications: the editor window's winbar shows the attached
datasource (`Database.winbar_text`, re-applied on `BufWinEnter` since `winbar` is window-local) and
the results window's winbar shows the Result/Output tabs, chips (status + row count, one per
filter, the sort; `highlights.chip_group` puts a group's colour on `AbcqlChip`'s background) and
on the right datasource/db • auto LIMIT • duration, dropping the datasource then the duration when
narrow (`build_results_winbar` gets the width; `WinResized` rebuilds it from `state.winbar_args`).
The "rows hidden by the filter" hint is a virtual line (extmark), so it doesn't shift `state.table_top_line`.
Tables are drawn as the grid or vertically (`state.results_view`, toggled with `x`, reset by
`UI.close`): `render` calls `grid_table` or `vertical_table`; the latter sets `state.vertical`
(`abcql.ui.vertical`: one buffer line per field plus the record line, mapped by `locate`/`line_of`) and
leaves the grid geometry (`current_widths`, `table_top_line`) nil. Cell features look up the cursor
through `cell_at`, which handles both. The results window's wrap/breakindent/scrolloff options are set
only by `apply_results_win_options`.
Errors and writes render as rich lines (`render_error`/`render_write`, `set_rich_lines`): an error is
split by `abcql.db.errors` (`parse`: code/SQLSTATE/message from go-sql-driver's `Error N (S): ...`;
`locate`: the spot from `near '...' at line N` or a reported name occurring once in the statement)
and placed with `display_opts.location` (`{bufnr, line, col, text}`, where the statement as sent
starts in the buffer; `Query.run` gets it as `opts.location`, batches from the failed statement),
which also feeds `Status.error_at` (an editor diagnostic, `Status.diagnostic_ns`, cleared with the
run marker) and `gd`. A write lists `warning_list`: after a write `runStatementCtx` calls the
engine's `warnings` (`engine` in `exec.go`: `kindFor` + `warnings`; MySQL's `SHOW WARNINGS` on the
same connection, so `runSQL` pins one even for a lone statement; capped at `maxWarnings`).
`UI.set_running` dims the previous result (`STALE_NS`, cleared by `render`) and labels it in the
winbar (`ResultsBar.stale`); `Status.running` marks the running statement blue. The results window shows one of two buffers: `results_buf` (Result tab, the
table) or `output_buf` (Output tab: the session's query log, `abcql.ui.output_log`).
`show_results_tab` swaps them (lifting `winfixbuf` for the swap; the `BufEnter` guard accepts
both), and `UI.display` always returns to the Result tab. The query is never drawn above the
table, not even for history entries. The log is in memory for the whole Neovim session (it
outlives `UI.close`; `create_output_buffer` attaches each new buffer with `OutputLog.attach`) and
is written by the query code, never by `UI.display`: `Query.run`/`run_batch` call
`OutputLog.start` (statements as sent, their locations) before invoking the backend and
`OutputLog.finish` (`results`, `history_ids`, `err`, `failed`, `session`) after; refusals and
tree browses use `OutputLog.add`; the `K` popup's `Follow.preview` isn't logged. Each statement
gets its own outcome line (an error naming no statement goes after the entry's statements). Each
entry is re-rendered in place by its line range (offsets from the line counts of the entries
before it; `MAX_ENTRIES` 500 drops the oldest, `MAX_SQL_LINES` cuts a statement), windows on the
last line follow new lines, and `OutputLog.at_line` (Output `<CR>` through `History.go_to`, `gd`)
and `OutputLog.line_of(history_id)` (`state.output_focus`, where the tab opens after history
navigation) map between lines and statements. `:AbcqlOutputClear` empties it. `UI.summary()` is
the winbar's status text in plain form (specs read it). Cell-level features in the results buffer (`K` popup, `yc`/`yr`, `<Tab>` motions) derive
byte offsets from `state.current_widths` and `state.table_top_line`, and map a data line to a row
through `state.visible_rows`, so anything that changes the table's rendering must keep those in
sync. Tables render through `abcql.ui.view`, a pure module that turns `state.current_view`
(single-column sort + AND-ed filters, reset on every `UI.display`) into indices into
`results.rows`; `state.current_results` stays exactly what the server returned. `UI.display`
sets the current result and calls the local `render`; `UI.refresh_view` re-renders after a view
change (`s`/`=`/`!`/`f`/`F`/`X`) keeping the cursor column. Column widths come from all loaded
rows, with the `▲`/`▼` indicator included in the header text. Results-buffer keys are declared once in
`RESULTS_KEYMAPS` (grouped `{ keys, action, description }`), which both binds them and builds the
`g?` legend float — add new keys there, not with a separate `vim.keymap.set`; the tree's keys
are declared the same way in `TREE_KEYMAPS` (same shape, same legend code, `show_keys_legend`). `gf` (follow a foreign key) hands the cell, the
result's query and datasource to `abcql.db.follow`, which asks the datasource's language server
(`abcql/follow`, see above) for the FKs the column belongs to and runs the SELECT of the
referenced row through `Query.run` (a picker when there are several). The `K` cell popup uses the same matching (`Follow.preview`, silent when
the column isn't a key or the schema isn't loaded) to append the referenced row (all its
columns, values cut to the popup width; the `SELECT` goes through `Query.execute_async` with `max_rows = 1`, so it skips
history) to the popup when the query returns. Export goes through
`UI.get_visible_results()` (the view's rows), not `UI.get_current_results()`. All highlighting goes through extmarks
(`highlights.add`); `nvim_buf_add_highlight`/`nvim_buf_set_option` are not used. The tree renders
to `lines, highlights` and keeps its node cache across redraws; `R` (`Tree.reload_node`) drops a
subtree and refetches, `Tree.reset()` drops everything (called from `:AbcqlDatasourceReload`).
The root node is never rendered (the winbar names the panel): line 1 is the first datasource. `K`
(`Tree.describe`) fetches columns/constraints/indexes through `Adapter:schema` (not the language
server, so it works without one) and renders `Tree.table_markdown`/`column_markdown`, which mirror
the Go hover's `tableMarkdown`/`columnMarkdown` — keep them in step — in
`vim.lsp.util.open_floating_preview`.

### Query lifecycle

SQL text analysis lives in the backend: `backend/internal/sqltext` (a byte-for-byte port of the
former Lua modules; positions are byte offsets, character classes ASCII-only) behind the one-shot
`abcql-backend analyze` command (`backend/analyze.go`). `abcql.db.analysis` calls it through
`Backend.call_sync` (`Analysis.TIMEOUT_MS`, 2 s): `run(request)` takes `text` (the backend splits
it with `sqltext.Scan`) or pre-split `statements` (tree-sitter's, see below; blank ones dropped),
an optional `cursor` (`cursor_index`, made 1-based, uses at_line semantics: the statement under
the line, else the next one) and `auto_limit`, and returns `abcql.AnalyzedStatement`s: position
(`text`, `start_line`, `start_col` — 0-based byte column of the first token after leading
comments — `end_line`), `first_keyword`, `is_write` (first keyword isn't SELECT/SHOW/DESCRIBE/
EXPLAIN/WITH/USE...), `schema_change` (CREATE/ALTER/DROP/RENAME), `implicit_commit`, `dangerous`,
`limit = {status, sql}`, `tables`, and the `auto_limit` they were computed with. Every fact derives
from the statement's `text` alone; an empty list means the input was blank. `Analysis.statement`
analyses one piece of SQL exactly as written, `with_limit` re-analyses statements whose
`auto_limit` differs from the datasource's (keeping their positions), and `tables` serves exports.
A failed analysis (stale binary, timeout) is the run's error. Lua keeps the policy: readonly,
confirmation, dangerous and implicit-commit decisions are all in `abcql.db.query`.

The scanner understands quotes, backtick identifiers and `--`/`#`/`/* */` comments (so `;` inside
those never splits, and several statements may share a line). When the tree-sitter `sql` parser is
installed and the tree has no errors (`query.treesitter`, default on), `Statements.split_treesitter`
slices the buffer by node columns in Lua and those statements are sent pre-split (the backend is
cgo-free, so it can't use tree-sitter). The dangerous lint (`sqltext.Dangerous`) walks top-level
tokens (paren depth 0, quotes/comments skipped) and returns `{keyword, table, pos, message}` for
UPDATE/DELETE with no WHERE (also after WITH, and with a LIMIT, worded "up to N [arbitrary]
rows"), a literal `WHERE 1`/`1=1`/`TRUE`, or TRUNCATE; for a pre-split statement it reports the
first dangerous statement inside its text. Not flagged: DROP, and multi-table
UPDATE/DELETE restricted by an inner JOIN with ON/USING (`hasInnerJoin`; comma, CROSS,
LEFT/RIGHT joins and a JOIN without ON/USING are still flagged). Detection is conservative
(unsure → not flagged). The switch is datasource `lint_dangerous` > `query.lint_dangerous`
(default on), via `Query.lint_dangerous_enabled`. The Go Exec-vs-Query choice (`isWriteQuery` in
`exec.go`, `sqltext.IsExec`: INSERT/UPDATE/DELETE/REPLACE after leading comments) uses the same
classifier.

`abcql.db.statements` holds only `split_treesitter`; there is no Lua SQL scanner left.

`abcql.db.query` has three entry points, which each analyse once before any prompt:
`execute_query_at_cursor` (the buffer with the cursor), `execute_selection` (the selection's
text) and `execute_buffer` (the whole buffer: one batch, stops on first error; when any statement
is dangerous it shows one upfront prompt listing them — whatever the policy, replacing the batch
prompt — so declining runs nothing), all of which go through `Database.ensure_datasource`. They
analyse with the attached datasource's auto-LIMIT (else the configured one), before the datasource
is resolved, so a blank cursor or empty buffer never prompts for one. The cursor and
single-statement selection then use `Query.run(sql, datasource, opts)`, the single-statement path,
which reuses `opts.analysis` only when it is of exactly `sql` with the datasource's auto-LIMIT
(else it analyses `sql` as one statement; a single-statement selection runs as written, leading
comments included): readonly guard → confirmation float (policy: datasource `confirm` >
`query.confirm`, default only for writes; a dangerous statement always gets the float, with the
reason in its title, whatever the policy or `opts.confirm`, unless `opts.dangerous_confirmed`;
a selection holding several statements runs as one batch like `execute_buffer`) →
`UI.set_running` (winbar timer) → the analysed `limit.sql` →
`Backend.invoke`
(handle kept for `Query.cancel`) → `abcql.history` save → `UI.display`. `Query.run` is the
single-statement path (cursor, single-statement selection); a multi-statement selection and
`execute_buffer` go through `run_batch` instead: the readonly guard and the up-front
confirm/dangerous prompt (`run_statements`, after `Analysis.with_limit` for the resolved
datasource) and the per-statement auto-LIMIT happen first, then
one `Query.execute_batch_async` request carries every statement (single connection, see above).
The response is mapped back: each executed statement is saved to history in order and logged
with its own outcome; the failing statement's error (whose lines get the error status), else the
last result that is a table or a write (so a trailing `COMMIT` doesn't hide the `INSERT`), is
displayed with `batch_position` (`statement 2 of 3`, a winbar chip), and `after_schema_change` runs for each executed statement (for every statement when the error
names none). Cancelling kills the process, so no partial results arrive: the error becomes "Query
cancelled; statements up to and including the one that was running may have been applied". Neither
a cancel nor a timeout stops the running statement on the server (the connection just drops), so it
may still complete and, in autocommit mode, commit; timeout errors get a note saying so. An open
transaction is rolled back. The backend request is built once per batch (`run_batch`), so a
malformed proxy URL is reported once. A selection's leading blank lines are trimmed and counted
(`get_selection_query` returns the count) so reported line numbers stay on the buffer lines. Results are rendered by
`abcql.ui.display` (error strings, `write`-type results, and `select`-type tables). History
navigation (`<C-o>`/`<C-i>`/`[h`/`]h` in the results buffer, or `:AbcqlHistoryBack`/`Forward`, both
through `UI.history_back`/`history_forward`) replays past query+result/error pairs into the same
results buffer. The live result (table or error) is kept in `state.live_result` and registered with
`History.set_live(display_opts.history_id)`, the id `History.save` returned; navigation skips
that entry wherever it is in the index (`nav_index`: a batch's shown result isn't always the
newest), so the first step back never shows the live result again. Entry ids are
`YYYYMMDD_HHMMSS_<microseconds>` and the index orders by them, so they must keep increasing.
`History.save` encodes the entry with `vim.json.encode` (not `vim.fn.json_encode`, ~5x slower on
1,000 rows; same decoded table) on the main thread, then `Storage.write_entry_async` writes and
fsyncs it on libuv's thread pool: until the write lands the entry sits in `Storage`'s `pending`
map, which `read_entry`/`list_entries` serve, so it is readable at once; pruning runs after the
write, a failed write is notified and drops the entry, `clear_all` and VimLeavePre wait for pending
writes (`Storage.flush`, `History.flush` in specs before reading files or deleting the directory).
A crash in the few ms between save and write loses that entry (accepted for history). Every row is
kept (no cap); an entry with result rows is `<id>.json` (the result without `rows`, marked
`rows_file = true`) plus `rows/<id>.json` (the rows, written first, decoded with
`vim.json.decode`); an error or a `rows_omitted` result is `<id>.json` alone.
`read_entry(id, { rows = false })` skips the rows file, `delete_entry`/`prune` remove it with its
entry, and `clear_all` deletes the whole `rows/` directory. Older releases' history files aren't
special-cased: an entry file without `rows_file` is read as it is, inline rows included.
`:AbcqlHistoryPick` is a `vim.ui.select` picker (`History.pick`) that can re-run, insert, or show an
entry. It lists `History.get_recent` summaries (read without rows) and passes `preview_item`
(Neovim 0.12.2's interface, used by fzf-lua; the default `vim.ui.select` ignores it): one scratch
buffer per entry (`History.preview_lines`: metadata as SQL comments, then the query), its
`filetype=sql` set with `noautocmd` so no FileType autocmd (abcql's attach, language servers)
fires, deleted after the choice.

### Export

The formatters live in `backend/internal/export` behind the one-shot `abcql-backend export` command
(`{format, headers, rows, engine, table, key_columns}` → `{lines, extension, charwise}`;
`{op: "list"}` → `[{name, description, extension, charwise}]`). Lua keeps the flow in
`abcql.export.init` (`export_current`: format and WHERE-column pickers, `slice` for the cell/row/
column scopes, file name, clipboard, "open it?"); `Export.export` sends the sliced, visible rows
with `Backend.call_sync("export", ...)` (`Export.TIMEOUT_MS`), the context's `engine`
(`adapter.ENGINE` of the result's datasource; none leaves identifiers bare) and `key_indices`
made 0-based. `abcql.export.registry` is the `list` answer, loaded once per session (a failure
isn't cached); unknown format names are refused in Lua, a formatter's error comes back as `Export
formatting failed: <message>`. Cells are strings with SQL NULL as `vim.NIL` (JSON `null`), and the
request carries the result's `typed_nulls` (`slice` keeps it), so the text `"NULL"` is exported as
text; without the flag (standalone callers) `"NULL"` is NULL too. JSON writes `null`, csv/tsv
write `NULL` for a typed NULL; values/rows/insert/update treat NULL as NULL, and values/insert/update quote strings
with the engine's `QuoteString` (MySQL-style without one). JSON needs no `jq`: keys in column
order, two-space indent like `jq .`. The export context's table
(INSERT/UPDATE formats) comes from `display_opts.tables`, the analysed tables of the statement a
run shows; a result without them (history replay, tree browse) is analysed on export
(`Analysis.tables` over the sent SQL).

### Buffer-scoped, not global, active datasource

`abcql.db.Database.buffer_datasources` maps `bufnr -> Datasource`, so different SQL buffers can be
attached to different datasources simultaneously; attaching one (`Database.attach_datasource`) also
starts/restarts that buffer's LSP client, sets its `winbar`, and fires the `User
AbcqlDatasourceAttached` autocmd (the tree listens to mark the active datasource; it also marks
the active database: the session's `state.database`, else the DSN's, redrawn on the `User
AbcqlSessionChanged` autocmd `abcql.db.session` fires on every state change). Buffers without
an attachment are resolved lazily by `Database.ensure_datasource` when a query runs: `-- abcql:
<name>` comment in the first 10 lines → configured `default` → last used datasource (if
`query.auto_attach`) → `vim.ui.select` prompt.
A `FileType sql` autocmd (`Database.attach_on_open`) attaches on open, but only for the comment or
the configured `default` — never the last-used/prompt fallbacks, which stay lazy.
