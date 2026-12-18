# Go backend

`abcql-backend` is a standalone Go module in `backend/`, built with `make build` into
`bin/abcql-backend` (git-ignored) and stamped with the release version
(`-ldflags "-X main.version=..."`). It's cgo-free: MySQL through `go-sql-driver/mysql`, SQLite
through the pure-Go `modernc.org/sqlite`, SOCKS5 through `golang.org/x/net/proxy`, and D-Bus through
`godbus/dbus/v5`.

The wire format of every subcommand is in [Backend CLI & protocol](/reference/backend-protocol).

## Dispatch

```mermaid
flowchart TD
  main["main.go run(args)"] -->|exec| execCmd["exec.go<br/>execRequest → runSQL / runBatch"]
  main -->|serve| serveCmd["session.go<br/>serve loop"]
  main -->|version| ver["version / version --json"]
  main -->|lsp| lspCmd["lsp.go → internal/lsp"]
  main -->|anything else| reg{{"commands registry<br/>map[string]command"}}
  reg --> analyze["analyze.go → internal/sqltext"]
  reg --> schema["schema.go → internal/dialect"]
  reg --> export["export.go → internal/export"]
  reg --> secret["secret.go → internal/keyring"]
```

`exec`, `serve`, `version` and `lsp` are dispatched explicitly. Every other one-shot command is an
entry in the `commands` registry, `func(json.RawMessage) (any, error)`. `runCommand` does the I/O:
it reads the request, calls the function, and writes the result, or `{"error"}` with exit status 1.
Adding a command is one registry entry plus one Lua `Backend.call`. See
[Adding a backend command](/development/adding-a-command).

## Files in `package main`

| File | Responsibility |
|---|---|
| `main.go` | Argument dispatch, `commands` registry, `runCommand` |
| `protocol.go` | `Request`, `Response`, `ProxyConfig`, `Statement`, JSON helpers (`flexInt`) |
| `exec.go` | Engine-independent execution: `runSQL` (timeout, Exec vs Query, row cap, cell formatting), `runBatch` / `runStatements` (one `*sql.Conn`, stop at first error) |
| `mysql.go` | `openMySQL`, `buildDSN` (adds `tls=preferred`), MySQL column kinds |
| `sqlite.go` | `openSQLite` (refuses a missing file, enables `foreign_keys`, busy timeout), SQLite column kinds |
| `proxy.go` | SOCKS5 dialer, TCP keepalive |
| `session.go`, `session_mysql.go` | `serve`: pinned connection, request loop, `KILL QUERY`, transaction state from `innodb_trx` |
| `schema.go` | `schema` command, `openDB` |
| `analyze.go` | `analyze` command |
| `export.go` | `export` command |
| `secret.go` | `secret` command |
| `lsp.go` | `lsp` command: reads the handover file and starts `internal/lsp` |

## Internal packages

Packages under `backend/internal/` never read stdin or write stdout. `package main` decodes the
request, calls them, and encodes the response.

| Package | What it does |
|---|---|
| `internal/sqltext` | SQL text analysis on byte offsets: `Scan` (splitting with quotes, backticks and comments), `SkipLiteral`, classification (`IsExec`, write, schema change, `ImplicitCommit`), the `Dangerous` lint, `ApplyLimit` (auto-LIMIT), table extraction |
| `internal/sqlcontext` | The completion context at a cursor: `LastClause`, aliases, `LastJoinedTable` |
| `internal/dialect` | Per engine (`MySQL`, `SQLite`, chosen by `dialect.For(engine)`): `QuoteIdent`, `QuoteString`, `IsSystemDatabase`, introspection (`Databases`, `Tables`, `Columns`, `Constraints`, `Indexes`, …) and `TakeSnapshot` |
| `internal/lsp` | The language server: protocol, documents, schema cache, completion, hover, diagnostics, code actions, follow |
| `internal/export` | The export formats |
| `internal/keyring` | A freedesktop Secret Service client: lookup / store, encrypted session, unlock prompts |

## Execution details

```mermaid
sequenceDiagram
  participant L as Lua (Backend.invoke)
  participant B as abcql-backend exec
  participant D as Database
  L->>B: spawn, write Request JSON to stdin, close stdin
  B->>B: decode, pick engine opener
  B->>D: open *sql.DB (TLS / SOCKS5 as configured)
  alt single sql
    B->>D: Exec (INSERT/UPDATE/DELETE/REPLACE) or Query
  else statements[]
    B->>D: db.Conn() — one connection
    loop each statement until error
      B->>D: Exec or Query on that conn
    end
  end
  D-->>B: rows / result
  B->>B: format cells (hex, BIT, DATE), record NULL positions, cap at max_rows
  B-->>L: one Response JSON on stdout, exit
  Note over B,D: process exit closes the connection:<br/>an open transaction rolls back
```

- **Exec vs Query** is `sqltext.IsExec`: INSERT / UPDATE / DELETE / REPLACE after leading
  comments. The same classifier is used everywhere.
- **Cells** are strings. A SQL NULL is the text `"NULL"` and its position goes in `nulls`, so
  older consumers keep working while new ones can tell it from the text `'NULL'`.
- **Row cap**: scanning stops after `max_rows` and `truncated` is set. Lua sends `max_rows = 0`
  for any statement with a top-level LIMIT (the user's or the added one).
- **Timeouts** apply per statement through a context deadline. In `serve`, a timer sends
  `KILL QUERY` from a side connection instead, because go-sql-driver closes the socket when a
  context ends, which would lose the session.

## Dialects and quoting

All SQL quoting goes through `dialect.QuoteIdent` / `QuoteString`. MySQL's `QuoteString` also
doubles backslashes, so a value can't end its literal. Names are **bound as query parameters**,
never spliced into introspection SQL. The only exception is SQLite's schema qualifier, which is
`QuoteIdent`ed. The language server's follow SQL and the `insert` / `update` exports use the same
functions.

## Testing

Plain `go test ./...` (`make test-backend`), with no mocking library. The keyring tests run a fake
Secret Service on a private `dbus-daemon` and are skipped without one. `ABCQL_TEST_KEYRING=1` runs
`TestLiveKeyring` against the real session keyring.
