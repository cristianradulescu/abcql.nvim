# Quick tour

This page takes you from nothing to a first result, using the sample database in the repository.

## 1. Start a sample database

The repository includes a Docker Compose stack: MySQL 8.4 loaded with the
[employees sample database](https://github.com/datacharmer/test_db) (6 tables, about 300,000
employees and 2.8 million salary rows).

```sh
make test-db-up     # start it and follow the import log (first import: a minute or two)
make test-db-down   # stop it later (ARGS=-v also deletes the data volume)
```

It listens on `localhost:33060` with user `dbuser` and password `dbpassword`. To change the port
or credentials, set `MYSQL_PORT`, `MYSQL_USER`, `MYSQL_PASSWORD` or `MYSQL_ROOT_PASSWORD` in a `.env`
file.

## 2. Point abcql at it

```sh
cp examples/.abcql.lua .abcql.lua
nvim examples/queries.sql
```

`examples/.abcql.lua` declares an `employees_test_db` datasource and makes it the project's
`default`, so every SQL buffer opened from this directory attaches to it. The editor's winbar then
shows `abcql › employees_test_db › employees`: the plugin, the datasource and the database.

## 3. Run a statement

Put the cursor on a query and press `<leader>Se` (or run `:AbcqlQueryRun`). The UI opens and the
results appear below the editor:

- `<Tab>` / `<S-Tab>` move between cells, and `K` shows the full value of a cell.
- `s` sorts by the column under the cursor. `f` filters the rows by text.
- `gf` on a foreign-key cell (for example `emp_no` in `salaries`) opens the referenced row.
- `o` switches to the **Output** tab: the SQL exactly as it was sent (with any added `LIMIT`) and
  the outcome.
- `g?` lists every key.

## 4. Explore

- `<leader>ST` opens the datasource tree. Expand tables with `<CR>` or `l`, and press `K` on a table
  to see its structure.
- Type `select * from ` and trigger completion. Tables, then columns, come from the live schema.
- Try `examples/dangerous.sql`: statements such as `DELETE FROM t` without a WHERE are underlined
  as warnings and always ask for confirmation before they run.
- `<leader>SH` opens the query history.

## Next steps

- [Datasources](./datasources): connect to your own databases.
- [Running queries](./running-queries): confirmations, row limits and batches.
- [Configuration reference](/reference/configuration): every option.
