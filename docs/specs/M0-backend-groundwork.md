# M0: Backend groundwork

## Goal

Prepare the backend and the Lua bridge so that later milestones can each add a backend subcommand
without changing shared code again.

## Scope

**In:**

- A Go package layout for new code (`backend/internal/...`) and a small command dispatcher in `main`.
- A generic one-shot JSON command helper on both sides: Go (`readRequest`/`writeResponse` reused by
  every subcommand) and Lua (`Backend.call(command, request, callback)` / `Backend.call_sync`).
- A runtime version handshake, so a stale `bin/abcql-backend` produces one clear error instead of
  "unknown command" or a JSON decode failure.

**Out:**

- Any logic move. That starts in M1.
- Changes to `exec`/`serve` request or response shapes.

## Current state

- `backend/main.go` switches on `os.Args[1]` (`version`, `exec`, `serve`); everything is in
  `package main`.
- `lua/abcql/backend/init.lua` exposes `invoke`/`invoke_sync`, hard-wired to the `exec`
  subcommand. `lua/abcql/backend/session.lua` spawns `serve`.
- The version is checked only by `:checkhealth abcql`. At runtime, a binary built from another
  release fails in whatever way the mismatch happens to cause.

## Design

### Go

- `backend/internal/` holds packages that later milestones add. `main` keeps `exec`/`serve` as they
  are, and gains a registry of one-shot commands:

  ```go
  type command func(raw json.RawMessage) (any, error)
  var commands = map[string]command{ /* "analyze": ..., added by M1 */ }
  ```

  A one-shot command reads all of stdin as JSON, runs, and writes one JSON object. On error it
  writes `{"error": "..."}` and exits 1, the same contract as `exec`.
- `abcql-backend version --json` prints `{"version": "X.Y.Z", "commands": ["exec", "serve", ...]}`.
  Plain `version` output stays unchanged (the healthcheck parses it).

### Lua

- `Backend.call(command, request, callback)` and `Backend.call_sync(command, request, timeout_ms)`
  wrap `vim.system({ path, command }, { stdin = json })` with the same `parse_result` handling as
  `invoke`. `invoke`/`invoke_sync` become `call("exec", ...)`.
- `Backend.ensure_compatible()` runs `version --json` once per Neovim session, lazily on the first
  `call`. When the version differs from `require("abcql").version`, or a needed command is missing,
  every `call` fails with:
  `abcql-backend is <x>, abcql.nvim is <y>: run "make build" in the plugin directory`.
  The result is cached, and `:AbcqlDatasourceReload` does not clear it (a rebuild needs a restart,
  as it does today). `dev` builds are accepted as compatible, with a one-time notice.

## Steps

1. Add `backend/internal/` with a `doc.go` that describes the layout. Move nothing yet.
2. Add the command registry and `version --json` in `main.go`, with tests in `main_test.go`.
3. Add `Backend.call` / `call_sync` and reimplement `invoke`/`invoke_sync` on top. Existing specs
   in `tests/abcql/backend/` must pass unchanged.
4. Add `ensure_compatible` and its spec (stub `vim.system` to return another version).
5. Update `CLAUDE.md` ("Go backend does the querying") to describe `call` and the handshake.

## Tests and acceptance

- `go test ./...` covers dispatch, unknown commands and `version --json`.
- Lua spec: a mismatched version produces the error above, once, for every caller.
- Manual: build the backend from an older tag, run a query, and see the rebuild message instead of
  a decode error.

## Benefits

- Every later milestone only registers a command and calls `Backend.call(...)`: no new spawning or
  parsing code.
- More logic in the backend makes a stale binary more likely to break things. The handshake turns
  that into a single actionable message.

## Behavior changes

- New: running with a mismatched backend stops with the rebuild message (today it may half-work).
  CHANGELOG: *Changed*.
