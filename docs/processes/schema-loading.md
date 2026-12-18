# Schema loading

Two consumers read the schema, through two different paths.

| Consumer | Path | Caching |
|---|---|---|
| Language server (completion, hover, diagnostics, follow) | `dialect.TakeSnapshot` inside `abcql-backend lsp` | Whole snapshot in memory, replaced on reload |
| Datasource tree, tree `K` | `Adapter:schema(op, target, cb)` → `abcql-backend schema` | The tree's node cache, until `R` or `:AbcqlDatasourceReload` |

## Snapshot (language server)

```mermaid
sequenceDiagram
  participant L as Lua
  participant S as lsp server
  participant D as dialect.TakeSnapshot
  participant DB as Database

  Note over S: after initialized, or abcql/refreshSchema
  S->>D: snapshot(request)
  D->>DB: open a fresh pool
  D->>DB: Databases
  par 4 databases at a time
    D->>DB: Tables, AllColumns, AllConstraints
  end
  D-->>S: {databases, tables, columns, constraints, errors, loaded_at}
  S->>S: swap cache (latest load wins)
  S-->>L: abcql/schemaLoaded {status, error, loaded_at}
  S-->>L: publishDiagnostics (every open document)
  L->>L: notify ERROR (failed) / WARN (partial)
```

Each snapshot step gets `timeout_ms`. Errors are collected per database, so one unreadable
database gives a partial load, not a failed one.

## Triggers

- The server starts (a datasource is attached to a buffer).
- `:AbcqlSchemaRefresh`: refreshes the buffer's client, or starts one when there is none.
- `Query.after_schema_change`: after a successful CREATE / ALTER / DROP / RENAME, when the
  datasource has a client.

## Tree fetches

The tree calls `Adapter:schema` once per expanded node (`databases`, `tables`, `columns`,
`constraints`, `indexes`). Requests are built with `build_backend_request`. An empty `target` is
sent as `vim.empty_dict()`, because an empty Lua table encodes as `[]`. These calls have no process
timeout (`Backend.call`'s 4th argument is `false`): the backend applies `timeout_ms` to each op.
