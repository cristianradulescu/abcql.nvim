# Changelog

All notable changes to abcql.nvim are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html). The plugin and
`abcql-backend` share one version; see [Versioning](README.md#versioning) for what counts as a
breaking change.

## [Unreleased]

## [2.3.0] - 2026-12-30

### Added

- Vertical results, like mysql's `\G` or psql's `\x`: `x` in the Result tab switches between the
  grid and one block per record with a line per field, for wide rows, narrow splits and single-row
  lookups. Long values wrap under the value column, the record line stays pinned while its fields
  scroll (`7 of 1,000`), and the cursor stays on the same record and column when switching. The
  grid is still the default; vertical applies to the results that follow until `x` is pressed again
  or the UI is closed.
- `]r` / `[r` in the Result tab go to the same column of the next / previous row or record.
- `:AbcqlOutputClear` empties the Output tab's query log.
- In the Output tab, `<CR>` shows the result of the statement under the cursor (`<C-o>`/`<C-i>`
  go on from there) and `gd` jumps to that statement in the editor.
- A `≡ statement 2 of 3` chip in the results winbar says which statement of a batch the result is.

### Changed

- The Output tab is now a log of every statement run in the Neovim session (newest last, the
  last 500 runs), not only the last run's SQL. Each statement of a batch is listed as it was
  sent, with its own outcome: row count, affected rows, `OK`, the error, or `not run` after the
  statement that failed. Queries run from the tree are logged too. Each run's header gives the
  local time with its UTC offset (`2026-12-22 14:29:31+02:00`).
- The `:AbcqlHistoryPick` preview shows the time with its UTC offset too.
- After a batch, the Result tab shows the last result that is a table or a write instead of the
  last statement's, so a trailing `COMMIT` no longer hides the `INSERT` or `SELECT` before it.
- A statement without a result set (`COMMIT`, `SET`, `USE`, DDL) shows `OK` instead of "No results".
- The results winbar shows `auto LIMIT` (without the number) and the duration as chips right
  after the row-count chip, instead of `auto LIMIT N` and the duration on the right, so they stay
  together on a wide window.
- The Result / Output tabs no longer look like the chips beside them: the active tab is bold,
  underlined text in `Title`'s colour instead of a `PmenuSel` block, and a `│` divides the tabs
  from the chips. `AbcqlTabActive` is now derived from `Title`.
- The results pane stands apart from the query editor: its winbar is a tinted full-width band
  (`AbcqlResultsBar`) and the pane has its own background (`AbcqlResultsNormal`, linked to
  `NormalFloat`).

### Fixed

- The sticky header of the results grid no longer covers the row the cursor is on.
- The Output tab no longer says a batch was "sent with an auto LIMIT" when none of its statements
  got one.

## [2.2.0] - 2026-12-20

### Added

- `ui.table_style`: `"minimal"` (new default) draws results with a single header rule, no box
  around the table and no spacer lines; `"boxed"` keeps the previous borders.
- `ui.run_marker`: `"sign"` (new default) marks the last executed statement with a green/red bar
  in the sign column and coloured line numbers (`AbcqlRunOkSign` / `AbcqlRunErrorSign`); `"line"`
  keeps the previous line background (`AbcqlRunOk` / `AbcqlRunError`).
- Results rows are numbered in a dim gutter before the first column (`AbcqlRowNumber`, links to
  `LineNr`); the numbers follow the rows as shown, after sorting and filtering. `ui.row_numbers =
  false` turns it off.
- Dates and datetimes in results have their own highlight group, `AbcqlDate` (links to `Type`).
- The results winbar shows a ✓ / ✗ / ⟳ status glyph for success, error and a running query
  (`⟳ running 3.2s`, with `<C-c> cancel` on the right).
- Results winbar chips (`AbcqlChip` background): a status chip (glyph and row count, `12/1,000`
  when a filter hides rows), one chip per filter (`≈ name = 'a'`, `≈ name ~ 'text'`) and one for
  the sort (`▲ total`). On the right: the datasource, `auto LIMIT`, the duration. In a narrow
  window the datasource is dropped first, then the duration; the chips stay.
- The results header marks the sorted column (`AbcqlHeaderSorted`, with ▲/▼) and puts `≈` in front
  of each filtered one (`AbcqlFilterMark`).
- Under a filtered table, a dim line says how many rows the filter hides and which keys undo it
  (`F` drops the last filter, `X` clears all).
- Errors in the results panel: the server's code in the status chip (`✗ Error 1327 (42000)`), the
  message on one bold line (`AbcqlErrorTitle`), then `file:line:col` with the source line and a
  `^` under the spot when the message says where (MySQL's `near '…' at line N`, or a reported
  name that occurs once in the statement). The error is also set as a diagnostic on that editor
  line until the next run, and `gd` in the results panel jumps to it (to the statement, for other
  results).
- Writes list each warning MySQL reported (`⚠ 1265  Data truncated …`) with a `⚠ N warnings`
  chip; `abcql-backend` reads `SHOW WARNINGS` after a write on the same connection and returns
  them as `warning_list` (`warnings` was always 0 before). A persistent session's open transaction
  is noted under the result, with the commit/rollback commands.
- While a query runs the previous result stays on screen, dimmed (`AbcqlStale`), and the winbar
  says what it is (`previous result · 10 rows · 2 min ago`); a blue bar marks the running
  statement (`AbcqlRunRunningSign`, or `AbcqlRunRunning` with `ui.run_marker = "line"`).
- A history entry's position is a chip, `↶ history 3/36` (`AbcqlHistory`).

### Changed

- The cell popup (`K`) is sized to its content instead of a fixed 80×20; a short value goes in
  the title (`dept_no = d009`) and the referenced row of a foreign key then takes its body. Its
  keys are in the footer, and `gf` in it follows the key.
- A write's result reads `3 rows affected` in bold, without the `✓ Query executed successfully`
  line; the status chip reads `✓ 3 affected`. Errors no longer start with `✖ Query execution
  failed`.
- `ui.tree_width` accepts a fraction of the screen width (below 1), like `ui.results_height`, and
  defaults to `0.3` (was 30 columns). A value of 1 or more is still a number of columns.
- The datasource tree right-aligns its metadata in one dim column (`AbcqlTreeMeta`): counts
  (`9 tables`), column types, `view`, and the datasource's engine. `●` marks the active datasource
  (`○` the others) instead of `(active)`, and a readonly datasource gets an `RO` badge
  (`AbcqlTreeReadonly`) instead of `[readonly]`. Under it, the database its queries run in (the
  DSN's, or the one a persistent session's `USE` moved to) is marked too: its name in
  `AbcqlTreeActive` and `●` in front of its count. A table's Constraints and Indexes folders are
  folded into one `keys & indexes` node (`1 · 2`: keys · indexes).
- The session's winbar segment moved to the right of the editor winbar: `● TX open · 3 rows
  modified` (was `TX ● 3 rows`), then `session #<connection id>`.
- Running several statements (the buffer, or a selection) marks every statement that ran, each
  green or red by its outcome, instead of only the last one (or the one that failed).
- Numeric columns in results are right-aligned.
- The results summary (row count, filters, sort, duration) moved from the line under the table
  into the results winbar; the footer line is gone.
- Results rows are no longer striped: `AbcqlRowOdd` is empty by default (was a link to
  `CursorLine`), so the cursor line shows on every row. To get stripes back, give `AbcqlRowOdd` a
  background (the cursor line is then hidden on those rows); they now stop at the table's edge
  instead of running to the window edge.
- `AbcqlHeader` defaults to bold `Normal` text (was `Title`), and `AbcqlTabActive` to `PmenuSel`
  (was `TabLineSel`), so the active tab stands out in colorschemes where `TabLineSel` is plain.
- The editor winbar separates `abcql › datasource › database` with `›`.
- The sticky results header (shown once the header row scrolls out of view) carries the header
  rule as an underline in the rule's colour (`AbcqlStickyHeader` / `AbcqlStickyBorder`, derived
  from `AbcqlHeader` / `AbcqlBorder` and `AbcqlHeaderSeparator`), so the pinned line looks like the
  in-buffer header and its rule.

### Fixed

- Abcql's highlight groups are defined again after a `:colorscheme` change, which clears them.
- The sticky results header no longer draws a border when `'winborder'` is set, and its header
  text (like the header row's) no longer takes the colour and italic of `AbcqlBorder`.
- Opening another SQL file in the editor window now moves the tree's active datasource/database
  marker to that buffer's datasource, and inserting from the tree or following a foreign key
  works on the buffer shown, instead of the one the UI was opened with.

## [2.1.0] - 2026-12-02

### Added

- `K` in the datasource tree shows the structure of the table under the cursor in a float, like
  `K` on a table name in the editor: its columns with their types and primary/foreign keys, then
  its indexes. On a column it shows the column's type and keys.
- `g?` in the datasource tree lists the tree's keys in a float, like in the results panel; the
  tree's winbar shows a `g? keys` reminder.
- Views have their own icon in the datasource tree (`~` with `ui.icons = false`).
- `l` / `h` in the datasource tree expand and collapse nodes: `l` on an expanded node moves to its
  first child, `h` on a collapsed node (or a column, key or index) moves to its parent.
- A datasource tree node shows `loading...` while its children are fetched, and expanding it again
  before they arrive no longer starts a second fetch.
- An expanded datasource tree node with nothing in it (a table without keys or indexes, a database
  without tables) shows `(none)` instead of nothing.
- The datasource tree shows a datasource's `[readonly]` mark and colors its name with its
  `highlight` group, like the editor's winbar.
- Datasource tree nodes show how many children they have loaded, e.g. `shop (6)` or `Indexes (2)`
  (a table counts its columns).
- `b` in the datasource tree browses the table under the cursor, like `<leader>Se` (which still
  works).

### Changed

- Query history keeps every row of a result instead of the first 1,000. An entry's rows are stored
  in a file of their own (`query_history/rows/<id>.json`), so listing history doesn't read them.
  Set `history_rows = false` to keep rows out of history. Going back to an older release after
  saving history with this one isn't supported: clear the history first (`:AbcqlHistoryClear`).
- `:AbcqlHistoryPick` shows the whole query, where and when it ran, and its outcome or error in the
  picker's preview, with pickers that support `vim.ui.select` previews (`preview_item`, Neovim
  0.12.2+, e.g. fzf-lua). The list line still starts with the query; it now squeezes runs of
  whitespace.
- The datasource tree no longer repeats its title: the `[ Data sources ]` line at the top is gone
  (the winbar already says "data sources"), so the first line is the first datasource. With no
  datasource configured the tree says so.

## [2.0.0] - 2026-12-02

Most of the plugin's logic (SQL analysis, schema introspection, the language server, export
formatting, keyring access) now runs in `abcql-backend` instead of Lua. Rebuild the backend after
updating (`make build`, which lazy.nvim's `build` step runs): a backend from 1.x is refused with a
message saying so. Configs, commands and keys keep working. Breaking: JSON export writes SQL NULL
as `null` instead of the string `"NULL"`; anything parsing those files should expect a JSON
`null`.

### Changed

- SQL analysis (statement splitting, write/read classification, the dangerous-statement lint,
  implicit-commit detection, auto-LIMIT) runs in `abcql-backend analyze` instead of Lua, so the
  backend and the plugin classify statements the same way. Running a query starts with one quick
  extra backend call (a few milliseconds).
- Schema loading (completion, hover, diagnostics) takes one `abcql-backend schema` call and one
  connection pool instead of a backend process and connection per query (1 + 3 per database),
  which is faster over TLS or a SOCKS proxy and lighter on the server. The datasource tree uses the
  same command; `abcql-backend schema` is new and documented in the README.
- A stale `abcql-backend` (built from another release) is now refused with one message saying to
  run `make build`, instead of failing in whatever way the mismatch causes. The check runs once
  per Neovim session, so restart after rebuilding. `abcql-backend version --json` reports the
  version and the subcommands the binary has.
- The SQL language server now runs as a separate process, `abcql-backend lsp` (one per
  datasource), instead of inside Neovim: loading the schema, completion and diagnostics no longer
  run on the editor's main thread, so typing in large SQL files no longer stalls on diagnostics.
  It shows up in `:LspInfo` and `:checkhealth vim.lsp`. The connection password reaches it through
  a private file it deletes on startup, never through LSP messages, so it stays out of the LSP log.
  Statement boundaries for completion and diagnostics now come from the backend's scanner rather
  than tree-sitter (running queries still uses tree-sitter when it is installed).
- Export formatting runs in `abcql-backend export`, and JSON export no longer needs `jq` (the
  `:checkhealth abcql` check for it is gone). JSON output keeps the column order, indented by two
  spaces as before.
- Keyring-backed datasource passwords (`secret = { service, account }`) are looked up and stored
  by `abcql-backend secret`, which talks to the Secret Service (GNOME Keyring, KDE Wallet,
  KeePassXC) over D-Bus: `secret-tool` (`libsecret-tools`) is no longer needed. Existing keyring
  entries and configs keep working. A locked keyring still shows its unlock prompt; one not
  answered within 20 seconds is now dismissed, and the timeout reads "keyring lookup timed out".
  `provider = "secret-service"` is accepted as another name for the default `"secret-tool"`, and
  `:checkhealth abcql` reports whether a keyring is available instead of looking for
  `secret-tool`.
- Saving a query to history no longer blocks the editor on writing and `fsync`ing the file, and
  encodes the entry about five times faster: after a 1,000-row result, about 1 ms on the main
  thread instead of about 9 ms. History files keep their format.
- `:AbcqlSchemaRefresh` keeps the previous schema for completion while it reloads, and starts the
  language server when the buffer has none. A failed or partial schema load is reported once.

### Fixed

- A text value `'NULL'` is no longer mistaken for SQL NULL. The backend now reports which cells
  are SQL NULL (`exec` responses gain a `nulls` list; cells keep the text `"NULL"`), so in the
  results a text `'NULL'` is plain text without the NULL highlight, sorts and filters (`=`/`!`) as
  text, is exported as a quoted string by `insert`/`update`/`values` and kept by `rows`, and can be
  followed with `gf`/`K`. JSON export writes SQL NULL as `null` instead of the string `"NULL"`.
  History entries saved by earlier releases read as before (every `NULL` text is SQL NULL).
- JSON export of a result whose column names contain a quote or a backslash produces valid JSON
  (`jq` used to fail on it).
- `:checkhealth abcql` no longer reports the tree-sitter `sql` parser as found when it isn't
  installed.
- Completion, hover and code actions on a line holding several statements use the statement under
  the cursor instead of the first one on the line, and the text after a `;` no longer counts as
  part of the statement before it. "Expand `*`" rewrites the `*` of that statement.
- The `JOIN` snippet's editable alias no longer replaces `alias.` inside a longer name in the
  join condition (for example the alias `e` inside `de.emp_no`).
- An `INSERT`/`UPDATE`/`DELETE`/`REPLACE` that starts with a comment (for example a selection
  `-- fix` + `UPDATE ...`) reports its affected-row count: the backend didn't skip leading
  comments when choosing how to run a statement, so it ran it as a query.
- Schema introspection binds database and table names as query parameters, so names containing a
  quote or a backslash load in the tree and completion.
- Exporting as `insert`/`update` after a buffer or multi-statement selection run names the table
  of the statement whose result is shown, instead of looking at every statement of the batch.

### Security

- Following a foreign key (`gf`, and the `K` popup's preview) quotes the key value correctly for
  MySQL when it contains a backslash: a value such as `\' OR 1=1 -- ` read from the database could
  end the string literal early and change the generated `SELECT`. MySQL string quoting (follow and
  the `insert`/`update` exports) now escapes backslashes in one place.
- The `values` export (a list for `IN (...)`) quotes strings for the datasource's engine like
  `insert`: it only doubled single quotes, so a value ending in a backslash, pasted into a MySQL
  query, could end its literal early.

## [1.0.0] - 2026-11-13

First stable release. Breaking changes to the public interface (commands, `setup()` options,
datasource config, default keys, highlight groups, the `AbcqlDatasourceAttached` event and the
`abcql-backend` CLI/JSON protocol) only land in a new major version from here on.

Requires Neovim >= 0.11.0, `nvim-lua/plenary.nvim`, and Go to build `abcql-backend`
(`make build`). Optional: `jq` (JSON export), `secret-tool` (Linux keyring), the tree-sitter `sql`
parser.

### Added

- **Connections**: MySQL servers and SQLite files from DSNs (`mysql://`, `sqlite://`). Datasources
  come from `setup()`, `~/.config/nvim/abcql/datasources.lua` and a project `.abcql.lua` (later
  wins), with `${VAR}` expansion, TLS options, SOCKS5 proxies and passwords kept in the Linux
  keyring (`secret-tool`) instead of the DSN.
- **Datasource management**: `:AbcqlDatasourceAttach`, `Add`, `Update`, `List`, `Reload` and
  `:AbcqlConfigInit`. Each buffer has its own datasource; a `default` datasource or a
  `-- abcql: <name>` comment attaches SQL files on open. Config files and history are written with
  private permissions.
- **Running queries**: the statement under the cursor, a visual selection or the whole buffer
  (`:AbcqlQueryRun`, `:AbcqlQueryRunSelection`, `:AbcqlQueryRunBuffer`), cancellable with `<C-c>` /
  `:AbcqlQueryCancel`. A selection or buffer runs as one batch on one connection and stops at the
  first error. Statement splitting understands quotes, backticks and comments, and uses tree-sitter
  when it parses cleanly. The last run statement is highlighted by its outcome.
- **Safety**: confirmation for writes (`confirm = "always" | "writes" | "never"`), `readonly`
  datasources, a dangerous-statement lint (UPDATE/DELETE without WHERE, `WHERE 1=1`, TRUNCATE) that
  warns while editing and always asks before running, and an auto-LIMIT for plain SELECTs plus a
  `max_rows` cap for everything else.
- **Persistent sessions** (opt-in, MySQL): `session = "persistent"` keeps one connection per buffer,
  so transactions, `SET @var`, `USE` and temporary tables survive between runs. The winbar shows
  the transaction state; `:AbcqlTransactionCommit`, `:AbcqlTransactionRollback` and
  `:AbcqlSessionClose` act on it. Implicit commits are confirmed, and a session with an open
  transaction asks Commit / Rollback (default) / Cancel before it goes away. abcql never commits on
  your behalf.
- **Results panel**: Result and Output (the SQL as sent) tabs, a sticky header, a cell popup (`K`),
  cell/row/column yank, `<Tab>` cell motions, local sort and filters, `gf` to follow a foreign key
  (the popup previews the referenced row), readable binary and BIT values, a `g?` key legend and a
  winbar with datasource, row count and duration or a running timer.
- **Schema tree**: databases, tables, columns, constraints and indexes, loaded lazily, with reload,
  filter, yank/insert of qualified names and table browsing. MySQL system schemas are listed next to
  the configured database.
- **SQL language features**: an in-process LSP with completion of databases, tables, columns and
  keywords, join conditions and foreign-key JOIN suggestions, hover, document and workspace
  symbols, code actions (run, browse, expand `*`, INSERT template) and diagnostics for unknown
  tables and dangerous statements. `:AbcqlSchemaRefresh` reloads the schema, which also happens
  after DDL.
- **Query history**: every run (success, error or cancellation) is saved, with in-place navigation
  (`<C-o>` / `<C-i>`, `:AbcqlHistoryBack` / `Forward`) and a picker (`:AbcqlHistoryPick`) to re-run,
  insert or show an entry. `history_rows = false` keeps the SQL and outcome without the rows.
- **Export**: `:AbcqlExport` to a file and `:AbcqlExportCopy` to the clipboard as CSV, TSV, JSON,
  Markdown, `INSERT` or `UPDATE` statements, a comma-separated value list or one value per line,
  honoring the current sort and filters.
- **abcql-backend**: a Go binary that runs queries through native drivers (no `mysql`/`sqlite3`
  CLI), usable standalone through a JSON protocol on stdin/stdout (`exec`, `serve`, `version`).
- **Health check**: `:checkhealth abcql` checks the backend, including that it was built from the
  same version as the plugin, the optional dependencies, the datasource config and keyring secrets.
- `require("abcql").version` and `make version` report the release version.

[Unreleased]: https://github.com/cristianradulescu/abcql.nvim/compare/v2.3.0...HEAD
[2.3.0]: https://github.com/cristianradulescu/abcql.nvim/releases/tag/v2.3.0
[2.2.0]: https://github.com/cristianradulescu/abcql.nvim/releases/tag/v2.2.0
[2.1.0]: https://github.com/cristianradulescu/abcql.nvim/releases/tag/v2.1.0
[2.0.0]: https://github.com/cristianradulescu/abcql.nvim/releases/tag/v2.0.0
[1.0.0]: https://github.com/cristianradulescu/abcql.nvim/releases/tag/v1.0.0
