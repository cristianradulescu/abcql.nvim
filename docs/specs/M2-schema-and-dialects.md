# M2: Schema introspection and dialects

## Goal

Move engine knowledge into Go: the introspection SQL, how its results are shaped, and identifier
and value escaping. The Lua adapters shrink to "which engine, and how to build the connection
request".

## Scope

**In:**

- A new Go package `backend/internal/dialect`: per-engine `QuoteIdent`, `QuoteString` and
  `IsSystemDatabase`, plus introspection (databases, tables, columns, constraints, indexes, and
  batched all-columns/all-constraints per database).
- A one-shot command `abcql-backend schema` with typed JSON results, including a `snapshot` op that
  loads everything the LSP cache needs in one process.
- The tree (`ui/tree.lua`) and the LSP cache loader (`lsp/cache.lua`) use it.
- Tree yank/insert (`y`/`i`) and "browse table" use qualified, escaped names returned by the
  backend.

**Out:**

- The callers of Lua escaping in `follow.lua` (moved in M3) and `export/*` (moved in M4).
  `escape_identifier`/`escape_value` stay on the Lua adapters until then.
- DSN parsing (stays in Lua, see [REFACTORING.md](REFACTORING.md)).

## Current state

- `db/adapter/mysql.lua` (332 lines) and `db/adapter/sqlite.lua` (249 lines) build
  INFORMATION_SCHEMA or `pragma_*` SQL as text, run it through `Query.execute_async` (one backend
  process and one fresh connection per call), and reshape the string rows into Lua tables.
- The LSP cache load (`Cache:load_schema`) makes 1 + 3N such calls for N databases: databases,
  then per database the tables, all columns and all constraints. With MySQL system schemas listed,
  N is often 5 or more, so 16 or more processes, each with its own TCP/TLS/auth handshake (and
  SOCKS proxy dial).
- Escaping lives in `MySQLAdapter:escape_identifier`/`escape_value` and the SQLite equivalents.

## Design

### `abcql-backend schema`

Request: the usual connection fields (same as `exec`: `engine`, `host`, `port`, `user`, `password`,
`database`, `options`, `proxy`, `timeout_ms`) plus:

```json
{ "op": "columns", "target": { "database": "employees", "table": "salaries" } }
```

| `op` | `target` | Result |
|---|---|---|
| `databases` | none | `[{name, system, qualified}]` |
| `tables` | `database` | `[{name, type, qualified}]` |
| `columns` | `database`, `table` | `[{...column fields}]` |
| `constraints` | `database`, `table` | `[{...constraint fields}]` |
| `indexes` | `database`, `table` | `[{...index fields}]` |
| `snapshot` | optional `databases` list | `{databases, tables: {db: [...]}, columns: {"db.table": [...]}, constraints: {"db.table": [...]}, loaded_at}` |

- Field names for columns, constraints and indexes mirror what the Lua adapters return today
  (`get_columns`, `get_all_constraints`, `get_indexes`), so callers only change *where* the data
  comes from. Write the exact field lists into this spec in step 1, taken from the adapters.
- Values are typed JSON (booleans and numbers), not `"NULL"` strings.
- `snapshot` opens one pool and runs the per-database queries concurrently (bounded, for example
  4 at a time). One failing database becomes an error for that database. The rest still load,
  matching today's per-database error messages.
- No `max_rows` cap: introspection is never truncated (today's `SCHEMA_QUERY_OPTS`).

#### Result shapes (recorded from the Lua adapters, step 1)

What the adapters returned before M2, and what each op returns now (every op answers
`{"result": ...}`; lists are never `null`):

| Lua method (before) | Returned | `schema` op (after) |
|---|---|---|
| `get_databases` | `string[]`: MySQL `SHOW DATABASES` filtered to the connection's database plus `information_schema`, `performance_schema`, `mysql`, `sys`; SQLite `pragma_database_list` without `temp`, by `seq` | `databases`: `[{name, system, qualified}]`, same filter and order |
| `get_tables(db)` | `string[]`: MySQL `INFORMATION_SCHEMA.TABLES` (unordered); SQLite `sqlite_master` tables and views, not `sqlite_*`, by name | `tables`: `[{name, type, qualified}]`, `type` `"table"` or `"view"`, ordered by name |
| `get_columns(db, t)` | `[{name, type}]` (SQLite by `cid`) | `columns`: `[{name, type, qualified}]` in ordinal order; `qualified` is `table.column` |
| `get_all_columns(db)` | `{table: [{name, type}]}` by ordinal position | snapshot `columns` |
| `get_constraints(db, t)` | `{primary_key: string[], foreign_keys: [{column, ref_table, ref_column, constraint}]}`; a SQLite FK without a target column references the parent's single-column primary key; SQLite names FKs `<table>_fk<id>` | `constraints`: same object |
| `get_all_constraints(db)` | `{table: {primary_key, foreign_keys}}`, an entry for every table with any key constraint | snapshot `constraints` |
| `get_indexes(db, t)` | `[{name, columns: string[], unique: boolean}]` by name then column position; a SQLite expression column is `"<expr>"` | `indexes`: same |

`qualified` is the escaped name the tree yanks and browses: `` `db` `` for a database,
`` `db`.`table` `` for a table, `` `table`.`column` `` for a column (MySQL backticks, SQLite
double quotes).

`snapshot` answers `{databases: string[], tables: {db: string[]}, columns: {"db.table": [{name,
type}]}, constraints: {"db.table": {primary_key, foreign_keys}}, errors: {db: message},
loaded_at}`. Every listed table has a `columns` entry. A database whose tables or columns fail to
load gets the message the Lua loader used (`Failed to load tables for database 'db': ...`,
`Failed to load columns for database 'db': ...`) in `errors`; constraint errors are ignored (best
effort, as before). A failure to list the databases fails the whole op.

### Lua

- `Adapter:schema(op, target, callback)` in `adapter/base.lua` builds the request with the existing
  `build_backend_request` and calls `Backend.call("schema", ...)`. `get_databases`, `get_tables`,
  `get_columns`, `get_constraints`, `get_indexes`, `get_all_columns` and `get_all_constraints`
  become thin wrappers, or their callers switch to `schema(...)` directly.
- `Cache:load_schema` makes one `snapshot` call.
- `mysql.lua` and `sqlite.lua` keep `ENGINE`, SQLite's `build_backend_request`/`resolve_password`
  overrides, and (until M3/M4) escaping. All SQL text leaves Lua.
- The tree takes `qualified` from the result for `y`, `i` and browse.

### Adding an engine afterwards

Go: a connection opener, column-kind mapping, and a `dialect` implementation. Lua: one adapter
registration with an `ENGINE` constant, and a DSN scheme in `dsn.lua`.

## Steps

1. Record the current adapter result shapes in this spec (field lists per op).
2. Create `internal/dialect` with quoting and system-database detection. Port the escaping cases from
   `adapter/mysql_spec.lua` and `adapter/sqlite_spec.lua`.
3. Add SQLite introspection with Go tests against a temp database file (same pattern as
   `backend/sqlite_test.go`).
4. Add MySQL introspection. Unit-test the SQL text and row mapping. Add a live test gated on an env
   var (for example `ABCQL_TEST_MYSQL_DSN`, the docker employees database), skipped when unset.
5. Add the `schema` command with every op, including concurrent `snapshot`.
6. Switch `lsp/cache.lua` to `snapshot`, and the tree to the per-op calls and `qualified`.
7. Delete the introspection SQL and row reshaping from the Lua adapters and trim their specs to
   request-building. Update `CLAUDE.md` (adapter pattern and "adding a new engine").

## Tests and acceptance

- Go: SQLite introspection end to end, MySQL mapping, quoting, snapshot partial failure.
- Lua: the tree and cache specs pass with a stubbed `Backend.call`.
- Smoke test: the tree expands the employees database, completion offers its tables and columns,
  and `:AbcqlSchemaRefresh` reloads.
- Measure: time to a loaded LSP cache on the employees database (and through the SOCKS proxy if
  one is available), before and after. Record the numbers in the PR.

## Benefits

- Schema loading drops from 1 + 3N processes and connections to one. That's noticeably faster over
  TLS or a SOCKS proxy, and less load on the server.
- Adding an engine (PostgreSQL, for example) becomes almost entirely Go work in one place.
- About 450 Lua lines removed (introspection SQL plus `"NULL"`-string row parsing).
- Typed schema data: no more string-to-boolean or string-to-number conversion of
  INFORMATION_SCHEMA rows in Lua.

## Behavior changes

- None intended. A partially failing snapshot reports per-database errors as today.
