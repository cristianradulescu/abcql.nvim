# Language server

The SQL language server is a real stdio process, `abcql-backend lsp` (`backend/lsp.go` +
`backend/internal/lsp`). It speaks LSP 3.17 with full document sync, and there's one process per
datasource.

## Responsibilities

| Side | Does |
|---|---|
| Lua, `abcql.lsp` | Starts, reuses and stops clients, attaches buffers, writes the credentials handover, runs code-action commands (`abcql.run`, `abcql.browse`), notifies schema-load failures |
| Go, `internal/lsp` | Keeps the documents it's sent (it never reads Neovim buffers), splits them with `sqltext.Scan`, holds the schema cache, and answers every feature |

## Startup and handover

```mermaid
sequenceDiagram
  participant Buf as SQL buffer
  participant L as abcql.lsp
  participant FS as stdpath("run")/abcql (0700)
  participant S as abcql-backend lsp
  participant DB as Database

  Buf->>L: datasource attached
  alt a client for this datasource exists
    L->>S: vim.lsp.buf_attach_client
  else
    L->>L: Backend.command_path("lsp") (version handshake)
    L->>FS: write_private(handover.json) — connection incl. password
    L->>S: vim.lsp.start{cmd, cmd_env = {ABCQL_CONNECTION_FILE}, init_options}
    S->>FS: read & delete handover (during initialize)
    S-->>L: initialize result
    L->>S: initialized
    S->>DB: TakeSnapshot (background, fresh pool, 4 databases at a time)
    S-->>L: abcql/schemaLoaded {status, error, loaded_at}
    S-->>Buf: publishDiagnostics for every open document
  end
```

- `init_options` carries `datasource`, `engine`, `database` and `lint_dangerous`. `settings`
  carries `datasource`, which `reuse_client` matches on.
- **Credentials never go in LSP messages** (the LSP log records them at DEBUG) or the environment.
  Only the handover file's *path* is in the environment. Lua deletes the file itself when
  `vim.lsp.start` fails, when an existing client was reused, and in `on_exit`. A missing file fails
  `initialize`.
- The client stops when its last buffer detaches (`LSP.stop`, also on `BufDelete`).

## The schema cache

- It loads in the background after `initialized` and is **replaced as a whole** on reload. A reload
  keeps serving the previous cache, the latest load wins, and every `abcql/refreshSchema` waiter
  gets its result.
- Until the first load, completion offers keywords only and unknown tables aren't reported.
- After each load, every open document's diagnostics are republished.
- Lua's `abcql/schemaLoaded` handler notifies a failed load (ERROR) or a partial one (WARN). Callers
  of `LSP.refresh_schema` don't report load errors again.
- `Query.after_schema_change` refreshes after a successful CREATE / ALTER / DROP / RENAME when the
  datasource has a client.

## Feature logic

- **Statement under the cursor**: `document.statementAt`. On a shared line it's the last statement
  starting at or before the cursor. Past a statement's `;`, the cursor isn't in it.
- **Completion context**: `sqlcontext.LastClause` picks the closest clause keyword before the
  cursor. Aliases and tables come from the whole statement.
- **Ranking**: `sortText` groups `rankJoin` < `rankPrimary` < `rankSecondary` < `rankKeyword`, so
  keywords always come last.
- **Join suggestions**: `joinConditions` (foreign keys grouped by constraint name, in either
  direction, then columns with the same name and type), applied to `sqlcontext.LastJoinedTable`
  after `ON`, or to every FK-linked table after `JOIN` (`joinTableSuggestions`, with the alias
  taken from the table's initials and de-duplicated within the statement).
- **Diagnostics**: unknown tables (skipping CTE names and CREATE / RENAME) and `sqltext.Dangerous`,
  unless `lint_dangerous` is off, which works without the schema. They're positioned from the
  statement text and **debounced 300 ms** per document.
- **Code actions**: `command`s (`abcql.run {uri, line}` → `Query.execute_at_line`,
  `abcql.browse {sql, uri}`) or `WorkspaceEdit`s (expand `*`, INSERT template).
- **Positions**: `utf-8` when the client offers it (Neovim does), which means byte columns like
  `sqltext`. Otherwise utf-16 / utf-32 are converted.

## `abcql/follow`

Used by `gf` and the `K` preview in the results panel.

Request: `{query, database, headers, column (0-based), row, typed_nulls}`. Lua sends
`typed_nulls = true`, so only a `null` cell is NULL.

Answer: `{targets: [{label, database, table, ref_database, ref_table, columns, ref_columns,
col_indices, sql | error}], schema_status}`. A target is a foreign key of the query's tables that
contains the column. A composite key needs all its columns in the result. `sql` is the SELECT of the
referenced row, quoted by the dialect (a bare number for a numeric column, qualified when outside
`init_options.database`). A NULL key gives an `error` instead.
