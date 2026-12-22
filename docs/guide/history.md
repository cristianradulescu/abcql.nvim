# Query history

Every run is stored: successes, errors and cancellations.

## Where and how much

- Location: `stdpath("data")/abcql/query_history` (usually `~/.local/share/nvim/abcql/query_history`).
- The newest **100 entries** are kept, each with **every row** of its result.
- Plain JSON, in a `0700` directory with `0600` files.
- An entry takes about as much disk as its rows as JSON, roughly 4.5 MB for 50,000 rows of six
  short columns.

::: warning Production data on disk
Result rows can contain production data. Set `history_rows = false` on a datasource (or
`query.history_rows = false` for all) to save only the SQL and the outcome (row count, duration,
error). Such an entry shows "Rows not saved in history" when replayed.
:::

## Browsing

| Command | Key in results | Action |
|---|---|---|
| `:AbcqlHistoryPick` | (`<leader>SH`) | Picker over recent entries: status, time, datasource, start of the query |
| `:AbcqlHistoryBack` | `<C-o>`, `[h` | Show the previous (older) entry in the results panel |
| `:AbcqlHistoryForward` | `<C-i>`, `]h` | Show the next (newer) entry |
| `:AbcqlHistoryInfo` | | Show how many entries there are and which one is shown |
| `:AbcqlHistoryClear` | | Delete all history |

In the picker, choose an entry, then:

- **re-run** it on its original datasource,
- **insert** the query below the cursor, or
- **show** the stored result.

With a `vim.ui.select` that supports previews (`preview_item`, Neovim 0.12.2+, for example
fzf-lua), the preview shows the whole query, where and when it ran (local time with its UTC offset,
`2026-12-22 14:29:31+02:00`), and its outcome or error.

Stepping back from a fresh result goes straight to the previous query, not to the result you're
already looking at.
