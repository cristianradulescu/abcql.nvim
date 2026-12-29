# Results panel

The results panel opens below the editor when a query runs. `:AbcqlResultsToggle` (or
`<leader>SR`) hides and shows it. Hiding it keeps the current result.

## Tabs

`o` switches between the two tabs:

- **Result**: the table, the affected-rows message, or the error (see [Outcomes](#outcomes)).
- **Output**: the query log of this Neovim session, newest last. Every run is one entry: a
  header (when it started, in local time with the UTC offset: `2026-12-22 14:29:31+02:00`; the
  datasource and database, a persistent session's connection and whether a transaction is open,
  the number of statements), then each statement exactly as it was sent
  (including an added `LIMIT`), with its own outcome on the line below it: `✓ 3 rows • auto LIMIT
  1000 • 5ms`, `✓ 1 row affected`, `✓ OK` for a statement without a result set (`COMMIT`, `SET`,
  DDL), `✗` and the error, or `– not run` for the statements after the one that failed. A batch
  that was cancelled or lost its connection reports nothing per statement, so its error follows
  all of them. Queries from the tree are logged too; the `K` popup's lookups are not.
  - `<CR>` on a statement shows its result (from history) in the Result tab, and `<C-o>` /
    `<C-i>` go on from there. `gd` jumps to the statement in its buffer.
  - The log follows new runs while the cursor is on its last line. Moving through history opens
    it on the statement of the result shown.
  - The log lives in memory: it keeps the last 500 runs and cuts a statement longer than 40
    lines. `:AbcqlOutputClear` empties it (history is kept).

When a batch (the whole buffer, or a selection with several statements) has run, the Result tab
shows the error of the statement that failed, else the last result that has something to show (a
table or a write, not a trailing `COMMIT`), with a `≡ statement 2 of 3` chip saying which one.

Running a query, or moving through history, always shows the Result tab.

## Winbar

The results winbar shows the Result / Output tabs (the active one underlined), a `│` divider, then
chips:

- the status chip: ✓ / ✗ / ⟳ and the row count (`✓ 1,000 rows`, or `✓ 12/1,000` when a filter
  hides rows), the affected count (`✓ 3 affected`), the error code (`✗ Error 1327 (42000)`), or
  the running timer (`⟳ running 3.2s`);
- right after it, a chip each: `auto LIMIT` when a LIMIT was added (highlighted when the result
  reached it) and the duration (`27ms`);
- `⚠ N warnings` after a write that left warnings;
- `≡ statement 2 of 3` when the result is one statement of a batch;
- `↶ history 3/36` while you look at a history entry, so a replayed result can't be taken for a
  fresh one;
- one chip per filter (`≈ name = 'a'`, `≈ name ~ 'text'`, `≈ ~ 'text'` for any column), in the
  order they were added;
- the sort (`▲ total`).

On the right: `☰ vertical` when results are shown [vertically](#vertical-results), the datasource and
database, and a `g? keys` reminder.
While a query runs: `<C-c> cancel`, and what the dimmed result under it is (`previous result · 10
rows · 2 min ago`). When the window is narrow the datasource is dropped first, then that label,
then the duration; the chips stay. `☰ vertical` goes before all of them.

## Outcomes

- **Error.** The message on one bold line, then where it happened: `queries.sql:27:7` and the
  source line, with a `^` under the spot when the message says where (MySQL's `near '…' at line
  N`, or an unknown column or table, an undeclared variable, a missing function, when that name
  occurs once in the statement). Without one, the location is where the statement starts. The
  error also goes on that editor line as a diagnostic (shown at the end of the line), until the
  next run. `gd` jumps there.
- **Running.** The previous result stays, dimmed, until the new one arrives; a blue bar marks the
  running statement in the sign column.
- **Write.** `N rows affected`, then one line per warning MySQL reported (`⚠ 1265  Data truncated
  for column 'gender' at row 2`, up to 100), and, in a [persistent session](/guide/sessions) with
  a transaction open, `● transaction open — :AbcqlTransactionCommit / :AbcqlTransactionRollback`.

## Table display

- `ui.table_style = "minimal"` (default) draws a header rule only. `"boxed"` draws borders around
  every cell.
- Rows are numbered in a dim gutter (`ui.row_numbers`). The numbers follow the rows as shown,
  after sorting and filtering.
- The header colours the sorted column (with ▲ / ▼) and puts `≈` in front of a filtered one.
- Numeric columns are right-aligned. Cells wider than `ui.cell_max_width` (50) are cut, and `K`
  shows the full value.
- Values are coloured by type: numbers, strings, booleans, dates, binary (`0x…`) and NULL each
  have a [highlight group](/reference/highlights).
- When the header scrolls out of view, a sticky copy stays pinned at the top of the window.

## Vertical results

`x` switches between the grid, which is the default, and one block per record with a line per field,
like mysql's `\G` or psql's `\x`. It suits wide rows, narrow splits and single-row lookups.

```
  7 ──────────────────────────────────────────── 7 of 1,000
       emp_no  10007
    last_name  Zielinski
    hire_date  1989-02-10
  8 ───────────────────────────────────────────────────────
       emp_no  10008
```

- The cursor stays on the same record and column when you switch.
- Vertical applies to the results that follow, and to history, until you press `x` again or close the
  UI.
- Every key works on the field under the cursor, from anywhere on its line. On a record line there
  is no field, but `yr` yanks the record. `j` / `k` move by field, and `]r` / `[r` go to the same field of
  the next / previous record.
- The record line stays pinned at the top while its fields scroll, with the record's position among
  the rows shown (after filtering).
- Long values wrap under the value column, up to 1,000 characters; `K` shows the rest. Newlines
  are drawn as spaces, as in the grid. Field names are cut at 30 columns.
- `ui.table_style`, `ui.cell_max_width` and `ui.row_numbers` only affect the grid. Export doesn't
  depend on the view.

## Keys

| Key | Action |
|---|---|
| `o` | Switch between the Result and Output tabs |
| `x` | Switch between the grid and [vertical results](#vertical-results) |
| `K` / `<CR>` | Show the full cell value in a float sized to it (`y` yanks it, `gf` follows the key, keys in its footer). A short value goes in the title (`dept_no = d009`). For a foreign-key cell the referenced row is shown too |
| `yc` / `yr` / `yC` | Yank the cell / row / column: asks for an export format and copies the result to the clipboard |
| `<Tab>` / `<S-Tab>` | Next / previous cell |
| `]r` / `[r` | Same column in the next / previous row or record (takes a count) |
| `gf` | Follow the cell's foreign key (run a query for the referenced row) |
| `s` | Sort by the column under the cursor (asc → desc → off) |
| `=` / `!` | Keep / drop rows whose value equals the cell under the cursor |
| `f` | Filter rows by text (`text` matches any column, `col:text` one column) |
| `F` / `X` | Remove the last filter / clear all filters and the sort |
| `<C-o>` / `<C-i>`, `[h` / `]h` | Older / newer history entry |
| `<C-c>` | Cancel the running query |
| `gd` | Go to the statement in the editor (for an error, where it points; in Output, the statement under the cursor) |
| `<CR>` (Output) | Show the result of the statement under the cursor |
| `g?` | Show this list in a float |

## Sorting and filtering

Sorting and filtering work on the **loaded rows** without re-running the query:

- Text filters are case-insensitive substrings. Filters combine with AND, and each is a chip in
  the winbar (see above).
- Under a filtered table a dim line says how many rows the filter hides, and that `F` drops the
  last filter and `X` clears them all.
- Numeric columns sort as numbers, with NULLs first when ascending.
- A new result, or moving through history, starts unsorted and unfiltered.
- Export and the cell keys (`K`, `yc`, `yr`, `yC`) act on what is shown.
- On a partial result (`auto LIMIT` or `max_rows` in the winbar), rows that weren't fetched aren't
  sorted or filtered.

## NULL vs `'NULL'`

Only SQL NULL is NULL. It's drawn with the `AbcqlNull` highlight. A text value `'NULL'` is ordinary
text: it sorts and filters as text, and is exported and followed as the string it is.

## Following foreign keys

`gf` on a foreign-key cell runs this as a new query:

```sql
SELECT * FROM <referenced table> WHERE <referenced column> = <value>
```

It lands in history, so `<C-o>` goes back.

- The key is found in the schema cache (the one completion uses), among the tables the query reads,
  by column name. A column renamed with `AS`, or computed by an expression, isn't recognised.
- A composite key needs all of its columns in the result.
- When the column belongs to several keys (in a join, for example), you pick one.
- A NULL key has nothing to follow.

## Row limits

A top-level `SELECT` (also `WITH … SELECT` and `UNION`) **without a LIMIT of its own** is sent with
`LIMIT n` added, so the server stops after `n` rows. The SQL in your buffer and in history stays as
you wrote it. The winbar shows `auto LIMIT` next to the row count when a limit was added, highlighted when the
result reached it, which means the result may be partial.

- `n` is the datasource's `auto_limit`, else `query.auto_limit`, else `query.max_rows` (1000).
  `0` or `false` turns the auto-LIMIT off.
- A statement with its own top-level `LIMIT` (including `LIMIT n OFFSET m` and `LIMIT m, n`) is
  never changed or capped. Writing a LIMIT is how you get more rows than the default.
- The LIMIT goes before a trailing `;` or comment, and before `FOR UPDATE` / `FOR SHARE` /
  `LOCK IN SHARE MODE`.
- A LIMIT inside a subquery, derived table, CTE body or parenthesised UNION branch doesn't count.
- Anything else (SHOW, EXPLAIN, CALL, `SELECT … INTO`, anything that isn't clearly a plain SELECT)
  is sent unchanged and capped at `query.max_rows` rows. When that cap is hit the winbar shows
  `showing first 1,000 rows (max_rows limit)`.
