# Keymaps

abcql sets **no global mappings**. The keys below are buffer-local to the results panel and the
tree. The `<leader>S…` mappings used in these docs come from the
[installation example](/guide/installation#lazy-nvim).

## Results panel

| Key | Action |
|---|---|
| `o` | Switch between the Result and Output tabs |
| `x` | Switch between the grid and [vertical results](/guide/results#vertical-results) |
| `K` / `<CR>` | Full cell value in a float (`y` yanks it, `gf` follows the key), plus the referenced row for a foreign key |
| `yc` / `yr` / `yC` | Copy the cell / row / column in a chosen export format |
| `<Tab>` / `<S-Tab>` | Next / previous cell |
| `]r` / `[r` | Same column in the next / previous row or record (takes a count) |
| `gf` | Follow the cell's foreign key |
| `s` | Sort by the column (asc → desc → off) |
| `=` / `!` | Keep / drop rows equal to the cell |
| `f` | Filter by text (`text` or `col:text`) |
| `F` / `X` | Remove the last filter / clear filters and sort |
| `<C-o>` / `<C-i>`, `[h` / `]h` | Older / newer history entry |
| `<C-c>` | Cancel the running query |
| `gd` | Go to the statement in the editor (for an error, where it points; in Output, the one under the cursor) |
| `<CR>` (Output) | Show the result of the statement under the cursor |
| `g?` | Key legend |

## Datasource tree

| Key | Action |
|---|---|
| `<CR>` | Expand / collapse |
| `l` / `h` | Expand or go to the first child / collapse or go to the parent |
| `f` | Jump to a loaded table |
| `K` | Describe the table or column |
| `y` | Yank the qualified name |
| `i` | Insert the qualified name in the editor |
| `b` / `<leader>Se` | Browse the table |
| `R` | Reload the node |
| `r` | Redraw |
| `g?` | Key legend |

## Confirmation float

| Key | Action |
|---|---|
| `<CR>` | Run |
| `q` / `<Esc>` | Cancel |

## Editor buffers

SQL buffers get the standard Neovim LSP mappings from the `abcql-lsp` client (`K` hover, `gO`
symbols, `gra` code actions, completion through your completion plugin). See
[Language features](/guide/language-features).
