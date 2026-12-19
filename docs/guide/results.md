# Results panel

The results panel opens below the editor when a query runs. `:AbcqlResultsToggle` (or
`<leader>SR`) hides and shows it. Hiding it keeps the current result.

## Tabs

`o` switches between the two tabs:

- **Result**: the table, the affected-rows message, or the error.
- **Output**: the SQL as it was sent to the server (including an added `LIMIT`), with the
  datasource, when it ran, and the outcome (row count, duration, the full error).

Running a query, or moving through history, always shows the Result tab.

## Winbar

The results winbar shows the Result / Output tabs, then chips:

- the status chip: ✓ / ✗ / ● and the row count (`✓ 1,000 rows`, or `✓ 12/1,000` when a filter
  hides rows), `error`, or the running timer;
- one chip per filter (`≈ name = 'a'`, `≈ name ~ 'text'`, `≈ ~ 'text'` for any column), in the
  order they were added;
- the sort (`▲ total`).

On the right: the datasource and database, `auto LIMIT N`, the duration and a `g? keys` reminder.
When the window is narrow the datasource is dropped first, then the duration; the chips stay.

## Table display

- `ui.table_style = "minimal"` (default) draws a header rule only. `"boxed"` draws borders around
  every cell.
- Rows are numbered in a dim gutter (`ui.row_numbers`). The numbers follow the rows as shown,
  after sorting and filtering.
- A dim row under the header shows each column's database type (`int`, `varchar`…;
  `ui.column_types = false` hides it).
- The header colours the sorted column (with ▲ / ▼) and puts `≈` in front of a filtered one.
- Numeric columns are right-aligned. Cells wider than `ui.cell_max_width` (50) are cut, and `K`
  shows the full value.
- Values are coloured by type: numbers, strings, booleans, dates, binary (`0x…`) and NULL each
  have a [highlight group](/reference/highlights).
- When the header scrolls out of view, a sticky copy stays pinned at the top of the window.

## Keys

| Key | Action |
|---|---|
| `o` | Switch between the Result and Output tabs |
| `K` / `<CR>` | Show the full cell value in a float (`y` yanks it). For a foreign-key cell the referenced row is shown too |
| `yc` / `yr` / `yC` | Yank the cell / row / column: asks for an export format and copies the result to the clipboard |
| `<Tab>` / `<S-Tab>` | Next / previous cell |
| `gf` | Follow the cell's foreign key (run a query for the referenced row) |
| `s` | Sort by the column under the cursor (asc → desc → off) |
| `=` / `!` | Keep / drop rows whose value equals the cell under the cursor |
| `f` | Filter rows by text (`text` matches any column, `col:text` one column) |
| `F` / `X` | Remove the last filter / clear all filters and the sort |
| `<C-o>` / `<C-i>`, `[h` / `]h` | Older / newer history entry |
| `<C-c>` | Cancel the running query |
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
you wrote it. The winbar shows `auto LIMIT 1000` when a limit was added, highlighted when the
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
