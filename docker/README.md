# Test MySQL server

`compose.yml` (repo root) runs a MySQL 8.4 server. `make test-db-up` starts it and loads the
generated `shop` database into it. The live tests (`tests/minimal_test.lua`, the
`ABCQL_TEST_MYSQL` Go tests) and the examples in `examples/` use this database.

## Usage

```sh
make test-db-up     # docker compose up -d --wait, then load shop (skipped when it's up to date)
make test-db-reset  # rebuild shop from scratch, e.g. after running examples/dangerous.sql
make test-db-down   # stop the server (add ARGS=-v to also delete the data volume)
make test-db-logs   # follow the server's log
```

The data comes from `backend/tools/exampledb` (`go run ./tools/exampledb mysql`, from `backend/`).
It connects as root, recreates `shop` from a fixed seed, so every build has the same rows, and
grants `MYSQL_USER`:

- `ALL PRIVILEGES` on `shop.*`;
- `PROCESS`, which a [persistent session](../docs/guide/sessions.md) needs: it reads
  `information_schema.innodb_trx`.

The first load takes about 15 seconds. Later runs see the version stored in
`shop.abcql_example_meta` and only re-apply the grants.

## The `shop` database

| Table            | Rows  | Notes                                                                      |
|------------------|-------|----------------------------------------------------------------------------|
| `categories`     | 50    | self-referencing `parent_id`                                               |
| `products`       | 2,000 | `DECIMAL`, `TINYINT(1)`, `BIT(4)`, `JSON`                                   |
| `customers`      | 50k   | `ENUM`, `VARBINARY` (hex), nullable columns, non-ASCII names and cities    |
| `orders`         | 200k  | ids grow with `ordered_at`; `total` is the sum of its lines                |
| `order_items`    | ~600k | composite primary key `(order_id, line_no)`, two foreign keys              |
| `accounts`       | 1,000 | `balance` equals the last `balance_after` in the ledger                    |
| `ledger_entries` | 1M    | signed amounts, running balance; transfers come in `transfer_out`/`transfer_in` pairs |
| `audit_log`      | 0     | scratch table for the write examples                                       |

## Connecting from abcql.nvim

`examples/.abcql.lua` has the datasources: `shop` (persistent session, the default),
`shop_oneshot` (the same database, one connection per run) and `showcase` (the SQLite file
`examples/showcase.db`, which needs no server). Use it from `examples/`, or copy it to the repo
root:

```sh
cd examples && nvim queries.sql
```

## Configuration

Override any of these with a `.env` file in the repo root, or with environment variables, for both
`docker compose` and `make`:

| Variable              | Default        | Notes                                                   |
|-----------------------|----------------|---------------------------------------------------------|
| `MYSQL_ROOT_PASSWORD` | `rootpassword` | Used by the generator to create `shop` and grant        |
| `MYSQL_USER`          | `dbuser`       | Non-root user granted `shop.*` and `PROCESS`            |
| `MYSQL_PASSWORD`      | `dbpassword`   | Password for `MYSQL_USER`                               |
| `MYSQL_PORT`          | `33060`        | Host port; change it if you already have MySQL there   |

The data lives in the `abcql_mysql_data` docker volume, so it survives `docker compose down`.
Use `make test-db-down ARGS=-v` to delete it.

Releases before the `shop` database loaded datacharmer/test_db's `employees` into the
`abcql_employees_mysql_data` and `abcql_employees_repo_cache` volumes. Nothing uses them any
more: remove them with `docker volume rm` (prefixed with the compose project name, see
`docker volume ls`).
