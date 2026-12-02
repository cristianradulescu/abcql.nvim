# M4: Export formatting

## Goal

Move every export formatter (`csv`, `tsv`, `json`, `values`, `rows`, `markdown`, `insert`, `update`)
into Go. Lua keeps the export *flow*: format and key-column pickers, scope slicing (cell, row,
column), the file name, clipboard and "open the file?".

## Scope

**In:**

- A new Go package `backend/internal/export` and a one-shot command `abcql-backend export`.
- JSON formatting in Go, which removes the `jq` dependency.
- Escaping for `insert`/`update` through `internal/dialect` (M2). After this milestone, Lua's
  `escape_identifier`/`escape_value` have no callers and are deleted.
- Optional final step: typed NULLs across the protocol (see "Optional: typed NULLs").

**Out:**

- The UI flow in `export/init.lua`: `export_current`, `select_format`, `select_keys`, `slice`,
  `finish`, `offer_to_open`, and the `yc`/`yr`/`yC` keys.
- Sorting and filtering. Exports keep using `UI.get_visible_results()`.

## Current state

- Formatters in `lua/abcql/export/` total about 510 lines, with specs of about 630 lines.
- `json.lua` builds JSON by string concatenation and pipes it through `jq .`, so `jq` is required.
  Header names are inserted without escaping, so a column named `a"b` produces invalid JSON and
  `jq` fails.
- Every cell is a string: the backend sends SQL NULL as the literal string `"NULL"`. `values`,
  `rows`, `insert` and `update` therefore treat a text cell whose value is `NULL` as SQL NULL
  (skipped, or written as `NULL`).
- `registry.lua` maps names to Lua formatter functions and descriptions for the picker.

## Design

### `abcql-backend export`

Request:

```json
{
  "format": "insert",
  "headers": ["id", "name"],
  "rows": [["1", "Ann"], ["2", "NULL"]],
  "engine": "mysql",
  "table": "users",
  "key_columns": [0],
  "nulls": null
}
```

Response: `{ "lines": [...], "extension": "sql", "charwise": false }`.

- `charwise` is true for `values`, which is pasted inline today.
- `{"op": "list"}` returns `[{name, description, extension}]` for the picker, replacing the Lua
  registry's descriptions.
- Each format's error messages ("No rows to insert", "No non-NULL values", ...) stay word for word,
  because the Lua flow shows them.

### JSON

- An array of objects. Keys follow column order (not Go's sorted map order) and are escaped
  properly. Indentation is two spaces, like `jq .`.
- Values stay strings, as today, unless typed NULLs are enabled (then `null`).
- Duplicate header names (joins) behave as today. Write the expected output down in the ported
  test.

### Lua

- `Export.export` and `finish` call `Backend.call_sync("export", ...)` with the sliced, visible rows,
  the table from M1's `tables`, the engine and the picked key columns.
- `registry.lua` becomes a cached `list` call. `register_format` is internal and is removed.
- `health.lua` drops the `jq` check.

### Optional: typed NULLs

This fixes the text `'NULL'` versus SQL NULL ambiguity. It touches the protocol, the renderer and
history, so it is the last step and can be deferred to its own release.

- `exec` responses (and every `results[]` entry) gain `nulls`: a sparse list of `[row, col]` pairs
  (0-based) for cells that are SQL NULL. Cells keep the `"NULL"` string, so older consumers are
  unaffected. The field is additive.
- Lua passes `nulls` through `QueryResult`, history (`Storage.write_entry`; entries without it read
  as today), `UI.get_visible_results()` (re-indexed after sort and filter) and the `export` request.
- Exports use `nulls` when present. The NULL highlight in the results buffer marks only real NULLs.
- Sorting with "NULLs first" uses `nulls` when present.

## Steps

1. Create `internal/export` with `csv`, `tsv`, `markdown`, `rows` and `values`, porting their specs.
2. Add `insert` and `update` with `dialect` quoting, porting `insert_spec.lua`/`update_spec.lua`
   (placeholder table, key columns, `IS NULL` keys).
3. Add `json` without `jq`: ordered keys, escaped headers. Port `json_spec.lua` and add a test for
   a header containing a quote.
4. Add the `export` command with `list`.
5. Switch `export/init.lua` and the registry. Delete the Lua formatters and their specs, and the
   Lua adapters' `escape_identifier`/`escape_value`. Update `health.lua`, the README's export
   section ("requires `jq`" lines) and `AGENTS.md` (External Binaries table).
6. *(Optional)* Typed NULLs as described above.

## Tests and acceptance

- Every ported case passes in Go. `export/init_spec.lua` covers the flow with a stubbed backend.
- Manual: `:AbcqlExport` for each format, `:AbcqlExportCopy`, and `yc`/`yr`/`yC` with `values` (it
  pastes inline). An `update` export with two key columns. JSON export with `jq` uninstalled.

## Benefits

- One fewer external dependency: `jq` is gone, and JSON export works everywhere.
- A correctness fix: JSON with unusual column names is valid.
- About 550 Lua lines removed, and all SQL quoting lives in one place (`dialect`), shared by
  exports, the LSP and follow.
- With typed NULLs, exports and the results view stop confusing the text `'NULL'` with SQL NULL.

## Behavior changes

- `jq` is no longer required. CHANGELOG *Changed*.
- JSON export with quotes or backslashes in column names now produces valid JSON. CHANGELOG
  *Fixed*.
- With typed NULLs: a text value `'NULL'` is exported as text. CHANGELOG *Fixed*.

## Implementation notes

- **Steps 1 to 5 shipped first; step 6 (typed NULLs) followed in its own change**, see "Typed
  NULLs" below.
- **One quoting implementation.** A security review of M3 found that MySQL's
  `dialect.QuoteString` didn't escape backslashes, so a foreign-key value such as `\' OR 1=1 -- `
  could end the literal in the follow `SELECT` (the Lua `escape_value` it replaced had the same
  flaw). `MySQL.QuoteString` now doubles backslashes, and `insert`/`update` use it instead of
  doubling them separately. Without a datasource (`engine` empty) identifiers stay bare and strings
  are quoted the MySQL way, as before. A second review found the same gap in `values` (it only
  doubled single quotes, and its output is pasted into `IN (...)`): it now quotes like `insert`, per
  engine.
- **Errors.** Unknown formats are refused in Lua against the cached `list` (same message as
  before, listing the backend's formats); every other formatter error comes back as `Export
  formatting failed: <message>`, with the messages of the Lua formatters ("No rows to insert",
  "No non-NULL values", "No WHERE column selected", ...).
- **JSON.** Matches `jq .` byte for byte on the cases checked: keys in column order, two-space
  indent, `[]` for no rows, non-ASCII kept as is, control characters as `\u00XX`. A repeated header
  keeps its first position and its last value, which is what `jq` did with the old output.
- **Markdown** pads by display width with a built-in table of East Asian wide ranges and
  zero-width marks (no new Go dependency); ambiguous-width characters count as one cell, Neovim's
  default `ambiwidth`.
- **Removed:** the Lua formatters and their specs, `Export.register_format`,
  `Registry.register`/`has`, the adapters' `escape_identifier`/`escape_value`, and the `jq` health
  check. `Export.export_csv`/`export_tsv`/`export_json` and `list_formats` stay.
- **Typed NULLs (step 6).** Decisions: JSON export writes SQL NULL as `null`; the grid shows a
  text `'NULL'` as plain text (no NULL highlight, no quotes). The backend part is as specced:
  `exec` responses (each `results[]` entry, serve replies) carry `nulls`, 0-based `[row, col]`
  pairs, always a list on a statement's response (`[]` when there are none) and absent from batch
  envelopes (`omitzero`); cells keep `"NULL"`. **Deviation in Lua:** instead of carrying `nulls`
  through `QueryResult`, history, `get_visible_results()` (re-indexed after sort and filter) and
  the export request, `to_query_result` replaces the listed cells with `vim.NIL` once
  (`abcql.db.nulls.apply`) and marks the result `typed_nulls`. Rows then describe themselves, so
  sorting, filtering, slicing and the 1,000-row history cut need no index bookkeeping, and history
  stores them as JSON `null`. Untyped results (history from earlier releases, a response without
  `nulls`) get the old rule through `Nulls.ensure` in `Storage.read_entry` and `UI.display`.
  For the same reason the export request gets a `typed_nulls` flag instead of `nulls` pairs (rows
  already carry `null`): with it only `null` is NULL, without it the text `"NULL"` is NULL too, as
  before. csv/tsv print a typed NULL as `NULL`, as they printed it before. `abcql/follow` gained
  the same flag, so a text `'NULL'` key can be followed.
