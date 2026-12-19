# Backend CLI & protocol

`abcql-backend` is a standalone binary. Each subcommand reads **one JSON request on stdin** and
writes **one JSON object on stdout**, except `serve` and `lsp`, which are long-lived. On failure it
writes `{"error": "..."}` and exits with status 1, so the output is always valid JSON.

| Subcommand | Kind | Purpose |
|---|---|---|
| `exec` | one-shot | Run one statement, or a batch on one connection |
| `serve` | long-lived, line-delimited JSON | A persistent session: one pinned connection |
| `analyze` | one-shot | SQL text analysis: splitting, classification, lint, auto-LIMIT, tables |
| `schema` | one-shot | Introspection: databases, tables, columns, constraints, indexes, snapshot |
| `export` | one-shot | Format result rows |
| `secret` | one-shot | Keyring lookup and store (Secret Service over D-Bus) |
| `lsp` | long-lived, LSP over stdio | The SQL language server |
| `version` | one-shot | `abcql-backend X.Y.Z`, or with `--json`: `{version, commands}` |

The CLI and this protocol are part of the [public interface](/development/releasing#public-interface).

## Connection fields

`exec`, `serve` and `schema` (and the `lsp` handover file) share these fields:

| Field | Type | Notes |
|---|---|---|
| `engine` | `"mysql"` \| `"sqlite"` | |
| `host`, `port`, `user`, `password` | | MySQL. `port` may be a number or a string |
| `database` | string | MySQL schema, or the SQLite **file path** |
| `options` | `{string: string}` | DSN query options, passed to the driver. MySQL gets `tls=preferred` unless `tls` is set |
| `proxy` | `{type, host, port}` | SOCKS5, dialed by the backend |
| `timeout_ms` | number | Per statement (per op for `schema`) |

## `exec`

Request: the connection fields, plus either

- `sql` and `max_rows` (`0` = no cap), or
- `statements: [{sql, max_rows}]`, run in order on **one connection**, which takes precedence over `sql`.

```sh
echo '{"engine":"sqlite","database":"/path/app.db","sql":"select null, '"'"'NULL'"'"'"}' \
  | bin/abcql-backend exec
```

Response for one statement:

| Field | Notes |
|---|---|
| `query_type` | `select` or `write` |
| `headers` | Column names |
| `rows` | `[[string]]`. A SQL NULL cell holds the text `"NULL"` |
| `nulls` | `[[row, col]]`, 0-based, for every SQL NULL cell. This is what tells NULL from the text `'NULL'` |
| `row_count`, `affected_rows`, `matched_rows`, `changed_rows` | |
| `warnings` | Number of warnings a write left (MySQL; always 0 for SQLite and reads) |
| `warning_list` | `[{level, code, message}]`: the first 100 of them (MySQL's `SHOW WARNINGS`, read on the same connection right after the write). Omitted when there are none |
| `truncated` | `true` when `max_rows` cut the result |
| `duration_ms` | |
| `error` | On failure |

Cell formatting: binary columns are hex (`0xCAFE`). BIT and DATE columns have their own formatting.

For a batch, the response has `results` (one response like the above per statement that
succeeded) and, on failure, `error` plus the 0-based `failed_index`. Later statements don't run.

## `serve`

1. The first stdin line is a connection request. The reply carries `session` or `error`.
2. Then newline-delimited requests `{id, op, ...}`:
   - `exec`, with `statements` as in a batch
   - `cancel`: `KILL QUERY` for the running statement
   - `close`
3. Each reply is one line with the same `id`. Every `exec` reply (errors too) carries a fresh
   `session`:

```json
{"connection_id": 42, "database": "shop", "autocommit": true,
 "in_transaction": true, "rows_modified": 3, "rows_locked": 1}
```

A second `exec` while one runs gets "session busy". A broken connection replies
`session_lost: true` and the process exits. EOF on stdin exits too, which rolls back any open
transaction. Opening needs the `PROCESS` privilege: MySQL error 1227 means the session is
refused.

## `analyze`

```sh
echo '{"text":"select * from t;\nupdate t set a = 1","cursor":{"line":2,"col":0},"auto_limit":100}' \
  | bin/abcql-backend analyze
```

| Request field | Notes |
|---|---|
| `text` | Split with the backend's scanner, or |
| `statements` | Pre-split `[{text, start_line, start_col, end_line}]` (tree-sitter's) |
| `cursor` | `{line (1-based), col (0-based byte)}`. Adds `cursor_index` (0-based): the statement on the line, else the next one |
| `auto_limit` | LIMIT to add to a plain SELECT, `0` = off |

Each analysed statement has: its position (`text`, `start_line`, `start_col`, `end_line`),
`first_keyword`, `is_write`, `schema_change`, `implicit_commit`, `dangerous`
(`{keyword, table, pos, message}`), `limit` (`{status, sql}`: `status` is `added`, `explicit` or absent when the statement is left alone, and `sql` is what to send), `tables`, and `auto_limit`. Fields that are false or empty may be left out.

## `schema`

The connection fields plus `op` and `target`. The answer is `{"result": ...}`.

| `op` | `target` | `result` |
|---|---|---|
| `databases` | | `[{name, system, qualified}]`. MySQL: the connection's database and the system schemas |
| `tables` | `database` | `[{name, type, qualified}]`, `type` is `table` or `view` |
| `columns` | `database`, `table` | `[{name, type, qualified}]` |
| `constraints` | `database`, `table` | `{primary_key: [...], foreign_keys: [{column, ref_table, ref_column, constraint}]}` |
| `indexes` | `database`, `table` | `[{name, columns, unique}]` |
| `snapshot` | optional `databases` | `{databases, tables, columns, constraints, errors, loaded_at}` for every database |

`qualified` is the name quoted for the engine (`` `db`.`table` ``, `"main"."t"`). Introspection is
never row-capped.

## `export`

```sh
echo '{"format":"insert","headers":["id","name"],"rows":[["1","Ann"]],"engine":"mysql","table":"users"}' \
  | bin/abcql-backend export
```

Request: `{format, headers, rows, engine, table, key_columns, typed_nulls}`. Rows are strings with
`null` for SQL NULL. Without `typed_nulls: true`, the text `"NULL"` also counts as NULL, the way
`exec` writes it. `key_columns` are the 0-based WHERE columns for `update`.

Response: `{lines, extension, charwise}`. `{"op": "list"}` answers
`[{name, description, extension, charwise}]`.

## `secret`

| Request | Answer |
|---|---|
| `{"op": "available"}` | `{available, provider, reason}` |
| `{"op": "lookup", "service", "account"}` | `{secret}`, without one trailing newline |
| `{"op": "store", "service", "account", "secret", "label"}` | `{ok: true}`. Replaces an item with the same attributes. `label` defaults to `abcql <account>` |

Every op takes optional `provider` and `timeout_ms` (default 20000, unlock prompt included).

## `lsp`

LSP 3.17 over stdio. The connection comes from the file named by `ABCQL_CONNECTION_FILE` (an
`exec`-style request without `sql`), which the server deletes while answering `initialize`.
Custom methods:

| Method | Direction | Shape |
|---|---|---|
| `abcql/refreshSchema` | request | → `{status, error}` after the reload |
| `abcql/schemaStatus` | request | → `{status: loading\|loaded\|error, error, loaded_at}` |
| `abcql/follow` | request | `{query, database, headers, column, row, typed_nulls}` → `{targets: [...], schema_status}` |
| `abcql/schemaLoaded` | notification (server → client) | Same as `schemaStatus`, after every load |

See [Language server](/architecture/language-server).

## `version`

```sh
$ bin/abcql-backend version
abcql-backend 2.1.0
$ bin/abcql-backend version --json
{"version":"2.1.0","commands":["analyze","exec","export","lsp","schema","secret","serve","version"]}
```

A plain `go build` reports `dev`.
