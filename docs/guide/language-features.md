# Language features

When a datasource is attached to a buffer, abcql starts its SQL language server,
`abcql-backend lsp`, with Neovim's built-in LSP client. The server is part of the backend binary,
so there's nothing else to install. Your usual LSP mappings and plugins (blink.cmp / nvim-cmp,
`K`, `gO`, code actions, symbol pickers) work in SQL files. The client is called `abcql-lsp` in
`:LspInfo` and `:checkhealth vim.lsp`.

There's one server process per datasource, shared by every buffer attached to it. Schema loading,
completion and diagnostics never block the editor.

## Features

| Feature | What you get |
|---|---|
| Completion | Databases after `USE`. Tables after `FROM` / `JOIN` / `INTO` / `UPDATE` (comma lists too). The statement's columns after `SELECT` / `WHERE` / `ON` / `SET` / `ORDER BY`…, including `alias.` and `table.` qualified. Keywords are always offered, ranked last |
| INSERT snippets | After `INSERT INTO`, each table also offers a `(columns) VALUES (…)` snippet with one tab stop per column |
| Join suggestions | After `ON`: conditions between the joined table and the others, foreign keys first (`de.emp_no = e.emp_no`, composite keys joined with `AND`), then columns with the same name and type. After `JOIN`: tables linked by a foreign key, as `dept_emp de ON de.emp_no = e.emp_no` snippets with an editable alias |
| Hover (`K`) | A table shows its columns, types, primary key and foreign keys. A column shows its type, table and key info |
| Document symbols (`gO`) | One symbol per statement, named by its first keyword and tables |
| Workspace symbols | Fuzzy lookup of the datasource's tables and columns |
| Code actions | Run this statement, browse the table under the cursor, expand `SELECT *` to the column list, insert an INSERT template |
| Diagnostics | Unknown tables (CTE names and `CREATE` statements are ignored), and [dangerous statements](./running-queries#dangerous-statements) |

Context comes from the statement under the cursor, so multi-line SELECT lists, aliases declared
after the cursor, and files with many statements all work. Table lookups are case-insensitive.

## The schema cache

- The schema loads in the background when the server starts and is shared by every buffer on the
  datasource. Until it has loaded, completion offers keywords only and unknown tables aren't
  reported.
- `:AbcqlSchemaRefresh` reloads it, or starts the server if it isn't running. The old schema keeps
  serving completion while the reload runs.
- A successful `CREATE` / `ALTER` / `DROP` / `RENAME` run through abcql reloads it automatically.
- A load that fails, or fails for some databases, is reported once.

The connection password reaches the server in a private file that it deletes on startup, never in
LSP messages, so it stays out of the LSP log. See [Security model](/architecture/security).
