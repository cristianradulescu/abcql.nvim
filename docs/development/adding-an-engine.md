# Adding a database engine

The backend is the only thing that opens database connections, so most of the work is in Go.

## Go

1. **Connection opener**: an engine file (like `mysql.go`, `sqlite.go`) with `open<Engine>` that
   returns a `*sql.DB`. Wire it into `openDB` in `schema.go` and add a branch in `execRequest` in
   `exec.go`.
2. **Column kinds**: a `ColumnType -> columnKind` function telling the formatter which columns are
   binary (hex `0x…`), BIT or DATE. `runSQL` in `exec.go` stays engine-independent.
3. **Dialect**: an implementation in `backend/internal/dialect` with `QuoteIdent`, `QuoteString`,
   `IsSystemDatabase` and introspection (`Databases`, `Tables`, `Columns`, `AllColumns`,
   `Constraints`, `AllConstraints`, `Indexes`), returning typed values. Bind names as query
   parameters, never splice them into SQL. Register it in `dialect.For(engine)`.
4. **Sessions** (optional): `serve` is MySQL-only today. A new engine would need its own
   transaction-state source and cancel mechanism, or should be refused in `db.session`.

## Lua

1. **Adapter**: `lua/abcql/db/adapter/<engine>.lua`, extending `base`, with an `ENGINE` constant.
   Override `build_backend_request` only if the connection fields don't fit (SQLite sends its
   path as `database`).
2. **Register it**: `connectionRegistry:register_adapter(scheme, AdapterClass)` in
   `abcql.db.Database.setup`.
3. **DSN scheme**: in `abcql.db.connection.dsn`. A file-based engine goes in `FILE_SCHEMES`.
4. **Editor prompts**: `abcql.config.editor` skips the password, keyring and proxy prompts for
   file DSNs. Check what applies to the new engine.

## Then

- Tests on both sides (Go tests per file, Lua specs that stub `vim.system`).
- Docs: [Datasources](/guide/datasources), [Feature status](/reference/feature-status),
  `README.md`, and a `CHANGELOG.md` entry.
