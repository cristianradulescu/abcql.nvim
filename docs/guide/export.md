# Exporting results

| Command | Effect |
|---|---|
| `:AbcqlExport [format]` | Write the current results to a file in the working directory (`query_YYYYMMDD_HHMMSS.<ext>`), then ask whether to open it |
| `:AbcqlExportCopy [format]` | Copy them to the clipboard (`+` and unnamed registers) instead |
| `yc` / `yr` / `yC` in results | Copy the cell / row / column in a format you pick |

Without a format, a picker lists them. Exports use **what is shown**: the current sort and filters
apply.

## Formats

| Format | Output | Notes |
|---|---|---|
| `csv` | RFC 4180 | Fields with commas, quotes or newlines are quoted, and quotes inside are doubled. NULL → `NULL` |
| `tsv` | Tab-separated | Tabs and newlines in values become spaces. No quoting |
| `json` | Array of objects | Keys in column order, two-space indent. Values are strings, SQL NULL is `null`. A repeated column name (a join) appears once, with the last value |
| `markdown` | GitHub pipe table | Padded to align. `\|` is escaped, line breaks become `<br>`. Written as `.md` |
| `values` | `1, 2, 3` on one line | For pasting into `IN (…)`. Bare numbers when every value is numeric, otherwise quoted for the engine. NULLs skipped. Copied charwise, so it pastes mid-line |
| `rows` | One value per line | Unquoted. NULLs skipped, newlines become spaces |
| `insert` | One multi-row `INSERT INTO t (cols) VALUES …;` | See below. Written as `.sql` |
| `update` | One `UPDATE t SET … WHERE …;` per row | See below. Written as `.sql` |

### `insert` and `update`

- The table comes from the query when it reads exactly one table. For joins, subqueries or anything
  unclear, a `<table>` placeholder is written for you to fill in.
- Numbers and BLOB hex (`0xCAFE`) are left bare, NULL becomes `NULL`, and everything else is a
  quoted string (leading zeros are kept). Identifiers and strings are quoted for the datasource's
  engine. MySQL also doubles backslashes.
- Column names are the result's headers, so alias computed columns
  (`SELECT a + b AS total`) to match the target table.
- `update` asks which columns form the `WHERE` condition, one at a time (choose `[Done]` to
  finish). Those columns are left out of `SET`, several are joined with `AND`, and a NULL key
  becomes `IS NULL`. At least one column must be left to set. Cancelling the picker cancels the
  export.
