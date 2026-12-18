# Datasource tree

`:AbcqlTreeToggle` (or `<leader>ST`) opens the explorer to the right of the editor. It's hidden by
default. When opened, it expands the datasource attached to the editor buffer, and that
datasource's database.

The tree goes datasource → database → table / view → columns, keys and indexes. Children load from
the database the first time a node is expanded.

## Keys

| Key | Action |
|---|---|
| `<CR>` | Expand / collapse |
| `l` / `h` | Expand (on an expanded node, go to its first child) / collapse (on a collapsed node, go to its parent) |
| `f` | Jump to a loaded table with `vim.ui.select` |
| `K` | Describe the table: columns with types and keys, then indexes. On a column, its type and keys |
| `y` | Yank the qualified, escaped name (`` `db`.`table` ``) |
| `i` | Insert that name at the cursor in the editor |
| `b` | Browse the table (`SELECT * … LIMIT 1000`). `<leader>Se` does the same |
| `R` | Reload the node from the database (picks up new tables) |
| `r` | Redraw |
| `g?` | Show this list in a float |

## What you see

- A node shows `loading...` while its children are fetched. Pressing `<CR>` or `l` again in the
  meantime does nothing.
- Once loaded, a node shows how many children it has: `shop (6)`, `Indexes (2)`. A table counts its
  columns. Counting never queries the database.
- An expanded node with nothing in it shows `(none)`.
- A datasource line carries the same marks as the editor's winbar: its `highlight` colour and
  `[readonly]`. The active datasource is highlighted.
- Views have their own icon (`~` with `ui.icons = false`).
- With MySQL, only the connection's database and the system schemas are listed.

`K` reads the structure from the database every time, so it works without the language server and
shows changes made since the node was expanded.
