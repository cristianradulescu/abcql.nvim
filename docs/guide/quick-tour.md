# Quick tour

This page takes you from nothing to a first result, using the sample databases in the repository.

## 1. Start a sample database

The repository includes two sample databases:

- **`shop`** (MySQL): a Docker Compose stack, MySQL 8.4 loaded with a generated shop: 50,000
  customers, 200,000 orders, about 600,000 order lines and a ledger of 1 million entries. It's the
  one for long results, foreign keys and transactions.
- **`showcase`** (SQLite): `examples/showcase.db`, committed to the repository, so it needs no
  server. It has 150 tables to scroll through in the tree and a 30-column table for the results
  panel.

```sh
make test-db-up     # start MySQL and load shop (first time: about 15 seconds)
make test-db-reset  # rebuild shop after you changed its data
make test-db-down   # stop it later (ARGS=-v also deletes the data volume)
```

It listens on `localhost:33060` with user `dbuser` and password `dbpassword`. To change the port
or credentials, set `MYSQL_PORT`, `MYSQL_USER`, `MYSQL_PASSWORD` or `MYSQL_ROOT_PASSWORD` in a `.env`
file.

## 2. Point abcql at it

```sh
cd examples
nvim queries.sql
```

`examples/.abcql.lua` declares the `shop`, `shop_oneshot` and `showcase` datasources and makes
`shop` the project's `default`, so every SQL buffer opened from this directory attaches to it (a
`-- abcql: <name>` comment at the top of a file picks another one). The editor's winbar then shows
`abcql › shop › shop`: the plugin, the datasource and the database. You can also copy the file to
the repository root and open `examples/queries.sql` from there.

## 3. Run a statement

Put the cursor on a query and press `<leader>Se` (or run `:AbcqlQueryRun`). The UI opens and the
results appear below the editor:

- `<Tab>` / `<S-Tab>` move between cells, and `K` shows the full value of a cell.
- `s` sorts by the column under the cursor. `f` filters the rows by text.
- `gf` on a foreign-key cell (for example `customer_id` in `orders`) opens the referenced row.
- `o` switches to the **Output** tab: the log of every statement run in this session, exactly
  as it was sent (with any added `LIMIT`), each with its own outcome.
- `g?` lists every key.

## 4. Explore

- `<leader>ST` opens the datasource tree. Expand tables with `<CR>` or `l`, and press `K` on a table
  to see its structure.
- Type `select * from ` and trigger completion. Tables, then columns, come from the live schema.
- Open `examples/showcase.sql` for the wide table, and the tree on the `showcase` datasource for a
  long list of tables.
- Try `examples/transactions.sql`: the `shop` datasource keeps a
  [persistent session](./sessions) per buffer, so a transaction stays open from one run to the next.
- Try `examples/dangerous.sql`: statements such as `DELETE FROM t` without a WHERE are underlined
  as warnings and always ask for confirmation before they run.
- `<leader>SH` opens the query history.

## Next steps

- [Datasources](./datasources): connect to your own databases.
- [Running queries](./running-queries): confirmations, row limits and batches.
- [Configuration reference](/reference/configuration): every option.
