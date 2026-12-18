# Introduction

`abcql.nvim` is a database client for Neovim, in the style of DataGrip and DBeaver. You write SQL
in an ordinary `.sql` buffer, run it, and read the results in a panel below the editor. A tree of
your datasources can sit beside it.

## What it does

| Area | What you get |
|---|---|
| Connections | MySQL servers and SQLite files from connection strings (DSNs), per-project and per-user config files, SOCKS5 proxy, TLS, passwords from the Linux keyring |
| Running SQL | The statement under the cursor, a visual selection, or the whole buffer as one batch on one connection; cancel with `<C-c>` |
| Safety | Confirmation for writes (configurable), `readonly` datasources, a lint for UPDATE/DELETE without WHERE and for TRUNCATE |
| Results | A table with cell popup, yank, sort, filter, foreign-key navigation (`gf`), and Result/Output tabs |
| Schema | A lazily loaded datasource tree, plus `K` table descriptions |
| Editing | Completion, join suggestions, hover, diagnostics, symbols and code actions from a built-in language server |
| History | Every run (success, error, cancel) is stored and can be replayed, re-run or inserted |
| Export | CSV, TSV, JSON, Markdown, `values`, `rows`, `INSERT`, `UPDATE`, to a file or the clipboard |
| Sessions | Optional persistent MySQL connection per buffer, so transactions and variables carry across runs |

## How it is put together

The plugin has two parts:

- **The Lua plugin** runs inside Neovim. It owns the UI, the configuration and the policy (when to
  confirm, which datasource to use).
- **`abcql-backend`** is a Go binary that ships in the same repository. It opens the database
  connections, analyses SQL text, formats exports, talks to the keyring and runs the language
  server.

You build the backend once with `make build`, and again after every update. See
[Installation](./installation). The [Architecture overview](/architecture/) has the details.

## Requirements

- Neovim 0.11.0 or later
- Go 1.26 or later, to build the backend
- Optional: the tree-sitter `sql` parser, for more precise statement boundaries
- Optional: a Nerd Font for the tree icons (set `ui.icons = false` without one)
- Optional, Linux: a Secret Service keyring (GNOME Keyring, KDE Wallet, KeePassXC) for stored
  passwords

The plugin targets Linux for now.
