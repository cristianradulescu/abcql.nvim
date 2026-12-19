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
- Metadata is right-aligned in one dim column: once loaded, how many children a node has
  (`9 tables`; a table counts its columns), a column's type, `view` for a view, the datasource's
  engine. Counting never queries the database.
- A table's primary/foreign keys and indexes are in one `keys & indexes` node under its columns,
  showing `keys · indexes` counts once loaded.
- An expanded node with nothing in it shows `(none)`.
- A datasource line uses its `highlight` colour. `●` marks the datasource attached to the editor
  buffer (`○` the others), and a readonly one gets an `RO` badge.
- Under the active datasource, the database the buffer's queries run in is marked too (accent
  colour, `●` before its count): the DSN's database, or the one a
  [persistent session](/guide/sessions)'s `USE` switched to.
- Views have their own icon (`~` with `ui.icons = false`).
- With MySQL, only the connection's database and the system schemas are listed.

`K` reads the structure from the database every time, so it works without the language server and
shows changes made since the node was expanded.
