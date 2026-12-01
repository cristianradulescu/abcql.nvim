# M3: Language server in Go

## Goal

Replace the in-process Lua language server (a hand-built RPC object handed to `vim.lsp.start`) with
a real stdio language server, `abcql-backend lsp`. It owns the schema cache, completion, hover,
symbols, code actions, diagnostics and foreign-key follow resolution. Neovim connects to it as to
any other language server.

## Scope

**In:**

- `abcql-backend lsp`: LSP 3.17 over stdio. Handles `initialize`/`initialized`/`shutdown`/`exit`,
  full document sync, `textDocument/completion`, `textDocument/hover`,
  `textDocument/documentSymbol`, `workspace/symbol`, `textDocument/codeAction`, and pushes
  `textDocument/publishDiagnostics`.
- Every feature of today's server, at parity. That includes statement-scoped context, alias and
  CTE resolution, ranked keywords, INSERT snippets, join-condition and join-table suggestions, the
  unknown-table and dangerous-statement diagnostics, expand `SELECT *`, and the INSERT template.
- The schema cache moves into the server, loaded with M2's `snapshot`.
- Custom methods for what Lua still needs:
  - `abcql/refreshSchema` (request, replies after reload)
  - `abcql/schemaStatus` (request: loaded / loading / error, replaces `LSP.has_schema`)
  - `abcql/follow` (request: foreign-key targets plus their SQL, replaces `Follow.targets` and
    `Follow.build_sql`)
- A secure handover of connection credentials to the server.
- Deleting the Lua server, parser, completion and cache, the LSP-only remainder of
  `statements.lua` (left by M1), and the escaping callers in `follow.lua`.

**Out:**

- The `abcql.run` and `abcql.browse` code-action commands stay client-side. They are executed by
  the `commands` table passed to `vim.lsp.start`, as today, and never reach the server.
- The `K` preview popup rendering, picking among several follow targets, and running the follow
  SELECT (including on the buffer's persistent session) stay in Lua.

## Current state

- `lua/abcql/lsp/server.lua` (908 lines), `parser.lua` (498), `completion.lua` (370), `cache.lua`
  (289) and `init.lua` (300) all run on Neovim's main thread. Diagnostics rescan the whole buffer
  300 ms after each change (`DIAGNOSTICS_DEBOUNCE_MS`). The server reads buffers with
  `nvim_buf_get_lines` rather than from document sync.
- `db/follow.lua` (351 lines) reads `LSP.get_cache()` directly for foreign keys.
- Specs: `tests/abcql/lsp/*` (about 1,250 lines) and `tests/abcql/db/follow_spec.lua` (308 lines).

## Design

### Process model

- One server process per datasource, as today's one client per datasource (`reuse_client` matches
  the datasource name). Buffers attach and detach, and Lua stops the client when the last buffer
  detaches.
- `vim.lsp.start({ name = "abcql", cmd = { backend, "lsp" }, cmd_env = {...}, init_options = {...},
  commands = build_commands(datasource) })`.
- `init_options` holds only non-secret settings: datasource name, engine, `lint_dangerous`,
  default database, and the `abcql.run`/`abcql.browse` command names.

### Credentials handover

Credentials must never appear in LSP messages: Neovim's LSP log records every message once the log
level is DEBUG. They must not go in the environment either: `/proc/<pid>/environ` keeps the
original environment for the life of the process, and other processes of the same user can read it.

- Lua writes the connection request JSON (with the resolved password and proxy) with
  `abcql.fs.write_private` to a file in a `0700` directory under `vim.fn.stdpath("run")`, and passes
  only its path as `ABCQL_CONNECTION_FILE` in `cmd_env`.
- The server reads the file and deletes it before answering `initialize`. If the file is missing or
  unreadable, `initialize` fails with a clear error and Lua reports it like a failed schema load
  does today.
- Lua also deletes the file if the client fails to start (cleanup on error).

### Positions

The server advertises `positionEncoding: "utf-8"` when the client offers it (Neovim does), so LSP
columns are byte columns, matching `sqltext`. If the client offers only UTF-16, the server must
convert.

### Schema cache

- The snapshot loads in the background after `initialized`. Until it is ready, completion offers
  keywords only and unknown-table diagnostics are skipped, which matches today's behavior with no
  cache.
- When loading finishes, diagnostics are republished for every open document.
- `abcql/refreshSchema` reloads. Lua calls it from `:AbcqlSchemaRefresh` and from
  `Query.after_schema_change`.

### Document analysis

- Statement splitting uses `sqltext.Scan` (M1). Context parsing ports `abcql.lsp.parser` into a Go
  package (`internal/sqlcontext`).
- Today the LSP splits with tree-sitter when available (through `Query.get_statements`); the Go
  server uses only the scanner. The run path (`abcql.run`, `<leader>Se`) still resolves statements
  in Lua, so execution behavior is unchanged.
- Diagnostics are debounced in the server (300 ms) and computed off Neovim's main thread.

### `abcql/follow`

Request: `{ query, database, headers, column, row }`, where `row` holds the result row's cells.
Response: `{ targets: [{ label, ref_database, ref_table, columns, sql }] }`. An empty list means
"not a key, or schema not loaded", and Lua stays silent as today. Lua's `follow.lua` keeps
`preview`/`preview_lines` (popup), the target picker and `follow` (run through `Query.run`).

### Transition switch

Steps 1 to 6 land on `main` behind an undocumented `vim.g.abcql_lsp = "go"` switch, so `main`
stays releasable while the Lua server remains the default. Step 7 makes Go the only server and
removes the switch. Release only after step 7.

## Steps

1. **Skeleton:** Content-Length JSON-RPC framing, `initialize`/`shutdown`/`exit`, document store
   (full sync). Go tests drive the server over in-memory pipes. Recommendation: hand-roll framing
   and the few protocol structs (eight methods) rather than adding an LSP framework dependency.
2. **Credentials and cache:** handover file, snapshot loading, `abcql/refreshSchema`,
   `abcql/schemaStatus`. Lua side behind the switch.
3. **Parser and completion:** port `parser.lua` and `completion.lua` with all of `parser_spec.lua`
   and the completion cases of `server_spec.lua`: clauses, aliases, CTEs, ranks, snippets, join
   suggestions with alias de-duplication.
4. **Hover, symbols, code actions:** port `table_markdown`/`column_markdown`, document and
   workspace symbols, and the code actions (run, browse, expand `*`, INSERT template). The
   commands keep their names and argument shapes.
5. **Diagnostics:** unknown tables (CTE and CREATE excluded) and dangerous statements through
   `sqltext.Dangerous`, with server-side debounce and republish after a schema load.
6. **Follow:** port `Follow.targets`/`build_sql`/`label` with `follow_spec.lua`, using `dialect`
   quoting from M2.
7. **Switch and delete:** Go server by default, remove the switch, delete `lsp/server.lua`,
   `parser.lua`, `completion.lua`, `cache.lua`, the LSP-only part of `statements.lua`, and the
   cache/escaping code in `follow.lua`. Trim `lsp/init.lua` to start/stop/attach, the handover and
   the commands. Replace the deleted specs with an `lsp/init_spec.lua` that checks the client
   config and handover.
8. **Smoke test and docs:**
   - Extend `tests/minimal_test.lua`: completion of an employees table and a column through the real
     server, plus one diagnostic.
   - Rewrite the "Fake in-process LSP client" section of `CLAUDE.md`.
   - Update the README's LSP section: it now runs as a separate process, visible in `:LspInfo` and
     `:checkhealth vim.lsp`.

## Tests and acceptance

- Every ported Lua case passes in Go. Lua keeps only integration specs.
- Manual parity on the employees database:
  - completion in a multi-line SELECT
  - completion after `alias.`
  - join suggestions after `JOIN` and `ON`
  - INSERT snippet
  - `K` hover on a table and on a column
  - `gO` symbols
  - code actions
  - dangerous and unknown-table diagnostics
  - `gf` and the `K` preview on a foreign key, including in a persistent session with an open
    transaction
- The handover file no longer exists after `initialize`. With `vim.lsp.set_log_level("debug")`,
  the LSP log contains no password.
- Typing in a 5,000-line SQL file shows no input lag from diagnostics (compare before and after).

## Benefits

- About 2,900 Lua lines removed: the server, parser, completion, cache, most of `lsp/init.lua`, the
  rest of `statements.lua`, and the cache half of `follow.lua`.
- Completion context, diagnostics and schema handling run off Neovim's main thread. Large files and
  large schemas stop costing editor responsiveness.
- A standard language server: inspectable with `:LspInfo`, `:checkhealth vim.lsp` and the LSP log,
  and testable as a black box from Go.
- SQL analysis has a single implementation: the M1 transitional Lua copy is gone.

## Risks

- **Largest milestone.** The switch keeps `main` releasable, but the parity checklist above must be
  run in full before step 7.
- **Behavior drift from tree-sitter splitting in the LSP only.** It affects completion context
  only, never execution. If it shows up in practice, add an `abcql/statements` push from Lua (its
  tree-sitter ranges) as a follow-up.

## Behavior changes

- None intended for users. `:LspInfo` now shows a real `abcql-backend lsp` process (CHANGELOG
  *Changed*: "the SQL language server now runs as a separate process").
