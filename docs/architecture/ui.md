# UI layout & state

## Layout

```
┌──────────────────────────────────────┬──────────────┐
│ editor   (winbar: abcql › ds › db)   │ tree         │
│                                      │ (optional,   │
│                                      │  hidden by   │
├──────────────────────────────────────┤  default)    │
│ results  (winbar: Result | Output •  │              │
│           ds/db • ✓ 12 rows • 3 ms)  │              │
└──────────────────────────────────────┴──────────────┘
```

`abcql.ui` owns one module-level `state` table (buffers, windows, visibility) for one editor +
results + optional tree layout. There's no multi-instance support.

## Window and buffer rules

- **The editor is the anchor.** A `WinClosed` autocmd on the editor window tears down the whole
  layout. Closing results or the tree only clears that panel's state.
- **Panels keep their buffers.** The results and tree buffers use `bufhidden=hide`, so toggling a
  panel off keeps its content. `UI.display` calls `UI.show_results` to re-open a hidden results
  window rather than recreating the layout.
- **Panels are pinned.** `winfixbuf` pins the results and tree windows to their buffers. A
  `BufEnter` guard sends any other buffer that lands there back to the editor window.
- **Buffer ownership.** On `UI.close()`, buffers abcql created (`editor_buf_owned`) are deleted.
  Your own buffers are left alone.
- **Circular dependency.** `abcql.ui.tree` and `abcql.ui` depend on each other. The cycle is broken
  with `Tree.set_display_fn(...)` and `Tree.set_redraw_fn(...)`, registered from `UI.open`.

## Context in winbars, not notifications

- **Editor winbar**: the attached datasource (`Database.winbar_text`), re-applied on `BufWinEnter`
  because `winbar` is window-local. With a persistent session it also shows the session segment,
  right-aligned.
- **Results winbar**: the Result / Output tabs (underlined text, `highlights.setup_tabs`), a `│`
  divider and chips (status, `auto LIMIT`, the duration,
  one per filter, the sort), then datasource / db on the right. `build_results_winbar` takes an
  `abcql.ui.ResultsBar` and the window width and drops the datasource, then the duration, to fit;
  `state.winbar_args` keeps its inputs so a tab switch or `WinResized` rebuilds it. Text inside a
  chip uses `highlights.chip_group(group)`, a copy of the group on `AbcqlChip`'s background.
  The bar is a full-width band (`highlights.setup_results_bar`) and the pane has its own background,
  both applied through the window's `winhighlight` (`highlights.RESULTS_WINHIGHLIGHT`), so the pane
  doesn't read as more of the editor; the sticky header float uses the same background.
  A history entry adds a `↶ history N/M` chip; while a query runs `ResultsBar.stale` labels the
  previous result, which `UI.set_running` dims with an extmark in its own namespace (`render`
  clears it).

## Errors and writes

- `render_error` splits the error with `abcql.db.errors.parse` (code and SQLSTATE go in the status
  chip) and, when the result has a `display_opts.location` (where the statement starts in the
  buffer), finds the spot with `abcql.db.errors.locate`: the line and snippet of MySQL's `near '…'
  at line N`, or a name the message reports (unknown column/table, undeclared variable) that
  occurs once in the statement. It shows `file:line:col` with the source line and a caret, sets
  the editor diagnostic (`Status.error_at`) and keeps the spot for `gd`.
- `render_write` shows the affected count, one line per `warning_list` entry and, for a live
  result in a persistent session, the open transaction; `UI.refresh_write` re-renders it on
  `User AbcqlSessionChanged`.

## Results rendering

```mermaid
flowchart LR
  resp["QueryResult<br/>(state.current_results,<br/>never modified)"] --> view["ui.view<br/>sort + filters<br/>→ row indices"]
  view --> render["render()<br/>widths, lines,<br/>extmark highlights"]
  render --> buf["results_buf"]
  render --> st["state.current_widths<br/>state.table_top_line<br/>(or state.vertical)<br/>state.visible_rows"]
  st --> keys["K · yc/yr/yC · Tab · gf<br/>map cursor → cell"]
```

- `state.current_results` stays exactly what the server returned. `state.current_view`
  (single-column sort + AND-ed filters) is reset on every `UI.display`.
- `UI.refresh_view` re-renders after `s` / `=` / `!` / `f` / `F` / `X`, keeping the cursor column.
- Column widths come from all loaded rows, with the `▲` / `▼` and `≈ ` marks counted in the
  header.
- The "rows hidden by the filter" hint is a virtual line (an extmark in the highlights
  namespace), not a buffer line, so it doesn't move `state.table_top_line` or the data rows.
- **Cell-level features** derive byte offsets from `state.current_widths` and
  `state.table_top_line`, and map a line to a row through `state.visible_rows`. Anything that
  changes the table rendering must keep these in sync.
- Export goes through `UI.get_visible_results()` (the view's rows), not
  `UI.get_current_results()`.

### Grid and vertical

`state.results_view` (`"grid"` or `"vertical"`, toggled by `x`) says how tables are drawn; it outlives a
result and is reset by `UI.close`. `render` calls `grid_table` or `vertical_table`, which return the lines
and a function that highlights them. A vertical result sets `state.vertical` (an
`abcql.ui.VerticalLayout`) and leaves the grid's geometry unset, so `state.vertical ~= nil` means the
buffer shows one.

- **One buffer line per field**, plus the record line, so `Vertical.locate` / `line_of` map a line to a
  record and a field by arithmetic. `cell_at` is the one lookup the cell features use for both views.
- **Nothing depends on the window width.** Long values wrap under the value column with
  `breakindentopt=column:N`, and the rule on a record line is overlay virtual text as long as the
  screen is wide, cut at the window's edge. `WinResized` re-renders only when the window outgrew it.
- **Window options** go through `apply_results_win_options`, called on every buffer swap and render: the
  Output tab and a vertical result wrap, the grid doesn't, and the user's own values
  (`state.results_win_options`, read when the window opens) come back for the others. The Result tab
  keeps `scrolloff` at 1 or more, because the sticky line covers the first line of the window.
- **The pinned record line** (`StickyHeader.update_record`) is drawn in a scratch buffer: it says
  `7 of 1,000`, which the record line in the buffer doesn't.
- `UI.refresh_view` keeps the cursor on its record and field (`restore_cursor`), across the switch too.

## Tabs

The results window shows one of two buffers: `results_buf` (Result) or `output_buf` (Output: the
session's query log, `abcql.ui.output_log`). `show_results_tab` swaps them, lifting `winfixbuf`
for the swap. The query is never drawn above the table.

## Output log

`abcql.ui.output_log` keeps the log in memory for the whole Neovim session (closing the UI keeps
it; `create_output_buffer` attaches each new output buffer with `OutputLog.attach`, which renders
every entry). The log is written by the query code, not by `UI.display`: `Query.run` and
`run_batch` call `OutputLog.start` with the statements as sent (and their buffer locations) before
the backend is invoked, and `OutputLog.finish` with every statement's result, the history ids,
the error and the failing statement (`failed`), and the persistent session's state. Refusals
(readonly, a failed keyring lookup) and tree browses are logged with `OutputLog.add`. An error
naming no statement (cancel, lost connection) is attached to the entry, not to a statement.

Each entry is rendered on its own (`render_entry`: lines, whole-line highlights in
`OutputLog.ns`, and `kinds`, which statement every line belongs to) and replaced in place by its
line range, computed from the line counts of the entries before it, so updating the running entry
or dropping the oldest one (`MAX_ENTRIES`) never redraws the rest. Windows whose cursor is on the
last line follow new lines. `OutputLog.at_line` maps a cursor line to its entry and statement
(`<CR>`, which goes through `History.go_to`, and `gd`); `OutputLog.line_of(history_id)` gives
`state.output_focus`, where the Output tab opens after history navigation.

A batch shows one result in the Result tab: the failed statement's error, else the last result
that is a table or a write, with `display_opts.batch_position` (`statement 2 of 3`) as a winbar
chip. History navigation skips the live result's entry wherever it is in the index
(`nav_index`), since that is not always the newest one.

## Keymaps

Results-buffer keys are declared once in `RESULTS_KEYMAPS` (`{ keys, action, description }`
groups), which both binds them and builds the `g?` legend. The tree's keys are declared the same
way in `TREE_KEYMAPS`. Add a key there, not with a separate `vim.keymap.set`.

## Tree

- Renders to `lines, highlights` and keeps its node cache across redraws. Metadata (counts, types,
  engine, badges) is right-aligned to the window's text width, which `UI.refresh_tree` passes in;
  `WinResized` re-renders. The root node is never
  rendered, so line 1 is the first datasource.
- `R` (`Tree.reload_node`) drops a subtree and fetches it again. `Tree.reset()` drops everything
  and is called from `:AbcqlDatasourceReload`.
- `K` (`Tree.describe`) fetches through `Adapter:schema`, not the language server, and renders
  `Tree.table_markdown` / `column_markdown`, which mirror the Go hover's `tableMarkdown` /
  `columnMarkdown`. Keep them in step.
- It listens for `User AbcqlDatasourceAttached` to mark the active datasource, and for
  `User AbcqlSessionChanged` (fired by `abcql.db.session` whenever a session's state changes) to
  move the active-database mark after a `USE`.
