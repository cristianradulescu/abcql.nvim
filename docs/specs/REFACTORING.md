# Moving logic from Lua to the Go backend

These specs move the parts of abcql.nvim that don't depend on Neovim out of Lua and into
`abcql-backend`. Each milestone can be released on its own: it leaves `make check && make test`
green, deletes the Lua it replaces in the same release, and keeps the public interface listed
under "Versioning" in the top-level `README.md`.

## Why

- **One implementation per concern.** Some logic exists twice today: the Go `isWriteQuery` regex
  (`backend/exec.go`) and the Lua `Statements.is_write` classify statements differently. Engine
  knowledge is split too: introspection SQL and escaping live in the Lua adapters, while connecting
  and cell formatting live in Go. Adding an engine means editing both sides.
- **Off Neovim's main thread.** Schema loading, statement scanning on every diagnostics pass,
  completion context parsing, and history JSON encoding plus `fsync` all run on the UI thread today.
  A Go process does that work without blocking the editor.
- **Fewer external dependencies.** `jq` (JSON export) and `secret-tool` (keyring) become
  unnecessary.
- **Stronger tests.** The pure logic (SQL scanning, lint, auto-LIMIT, exports) is tested with Go
  table tests that run in milliseconds and need no headless Neovim.
- **A smaller Lua surface.** About 4,500 of roughly 13,000 Lua lines move (estimates per milestone
  below). What remains is Neovim integration: windows, keymaps, prompts and config files.

## What Go owns and what Lua owns

| Go backend owns | Lua keeps |
|---|---|
| SQL text analysis: splitting, classification, dangerous lint, implicit commit, auto-LIMIT, table extraction | Windows, buffers, winbars, highlights, keymaps, the results renderer (`ui/*`) |
| Engine dialects: introspection SQL, identifier/value escaping, qualified names | Confirmation and readonly *policy* and its prompts (Go reports facts, Lua decides and asks) |
| The SQL language server (completion, hover, symbols, code actions, diagnostics, schema cache) | Config files: `.abcql.lua` / `datasources.lua` are Lua, loaded with `vim.secure.read`, and edited textually by `config/editor.lua` and `config/loader.lua` |
| Foreign-key follow target resolution and its SQL | Sorting and filtering the result view (`ui/view.lua`: interactive, on rows already in memory) |
| Export formatting | Session lifecycle prompts (Commit/Rollback/Cancel) and the `bufnr -> session` map |
| Keyring access | DSN parsing, masking and password editing (`dsn.lua`, used synchronously by the editor menus) |
| History storage (optional, M6) | History navigation state, the picker, tree-sitter statement splitting (`query.treesitter`) |

Rule of thumb: if the code needs a Neovim API, the user's attention, or synchronous answers inside
a keypress handler, it stays in Lua. If it is a pure function of SQL text, results or engine
metadata, it moves.

**DSN parsing stays in Lua** on purpose. The editor menus need `mask`, `strip_password` and
`set_password` synchronously. Moving only `parse_dsn` would mean parsing DSNs in two languages,
which is worse than the current single Lua implementation.

## Milestones

| # | Spec | Depends on | Lua removed (approx.) | User-visible |
|---|---|---|---|---|
| M0 | [Backend groundwork](M0-backend-groundwork.md) | none | ~0 | Clear error when the backend binary is stale |
| M1 | [SQL analysis in Go](M1-sql-analysis.md) | M0 | ~300 | Consistent write/read classification; no other behavior change |
| M2 | [Schema introspection and dialects](M2-schema-and-dialects.md) | M0 | ~450 | Faster schema loading; adding an engine becomes mostly Go-only |
| M3 | [Language server in Go](M3-language-server.md) | M1, M2 | ~2,900 | Editing no longer blocks on schema/diagnostics work; `:LspInfo` shows a real server |
| M4 | [Export formatting](M4-export.md) | M1, M2 | ~550 | `jq` no longer needed; optional typed-NULL fix |
| M5 | [Keyring access](M5-keyring.md) | M0 | ~100 | `secret-tool` no longer needed; macOS Keychain support |
| M6 | [History storage](M6-history-storage.md) *(optional)* | M0 | ~250 | No `fsync` on the UI thread after each query |

Recommended order: M0 → M1 → M2 → M3 → M4. M5 and M6 are independent (any point after M0), and
are the easiest to defer: M5 carries implementation risk and M6 starts with a measurement that may
show it isn't needed. M3 is the largest
milestone and is split into steps that can be merged separately, but it should be *released*
together (see its spec).

## Conventions for every milestone

- **Port the tests first.** Before any Lua code switches over, port the relevant Lua spec cases into
  Go table tests (`backend/**/*_test.go`). Those cases are the parity oracle: the Go
  implementation must pass them unchanged. Divergences that are intentional fixes are listed in the
  milestone's "Behavior changes" section.
- **Switch, then delete.** Switch the Lua callers to the backend, then delete the Lua module and
  its spec in the same release. Replace them with a thin Lua spec that stubs the backend call
  (`vim.system` or `Backend.call`), following the existing stubbing style in `tests/abcql/`.
  A temporary dual implementation is allowed only where a spec names it and says which later
  milestone removes it.
- **Additive protocol.** New subcommands and new JSON fields only. `exec`, `serve`, `version` and
  their request/response shapes keep working, since they are part of the public interface.
  Each new subcommand is documented in the backend section of `README.md`.
- **Packages.** New Go code goes in packages under `backend/internal/` (for example
  `internal/sqltext`, `internal/dialect`), not in `package main`, so packages and their tests stay
  separate. `main` only parses commands and does JSON I/O.
- **CHANGELOG.** Each user-visible effect (dependency removed, behavior fixed) gets a line under
  `## [Unreleased]`. Pure moves don't.
- **Docs.** Update `CLAUDE.md`'s architecture section and `AGENTS.md` in the release that changes
  the architecture they describe.

## Status

- [x] M0 Backend groundwork
- [x] M1 SQL analysis in Go
- [x] M2 Schema introspection and dialects
- [x] M3 Language server in Go
- [x] M4 Export formatting (typed NULLs in a follow-up change)
- [x] M5 Keyring access (macOS Keychain deferred)
- [x] M6 History storage (optional): not needed as specced; a Lua-only fix instead (see its notes)
