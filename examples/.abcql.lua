-- Datasources for the examples. `make test-db-up` starts the MySQL server and loads the `shop`
-- database; `showcase` is a SQLite file committed next to this one (no server needed).
-- Use it from examples/ (`cd examples && nvim queries.sql`) or copy it to the repo root.

-- Resolved from the working directory, so it works in both places.
local showcase = vim.uv.fs_stat("showcase.db") and "showcase.db" or "examples/showcase.db"

return {
  -- Attached automatically to every SQL buffer in this project
  -- (override per file with a `-- abcql: <name>` comment on the first lines).
  default = "shop",
  datasources = {
    -- One connection per SQL buffer, kept across runs: transactions, `SET @var` and temporary
    -- tables survive from one run to the next (examples/transactions.sql). The docker user has
    -- the PROCESS privilege this needs.
    shop = {
      dsn = "mysql://dbuser:dbpassword@127.0.0.1:33060/shop",
      session = "persistent",
    },
    -- The same database, one connection per run (examples/batch_sessions.sql).
    shop_oneshot = {
      dsn = "mysql://dbuser:dbpassword@127.0.0.1:33060/shop",
      session = "oneshot",
    },
    -- 150 tables to scroll in the tree, and one 30-column table for the results panel
    -- (examples/showcase.sql). Read-only, so the committed file stays as it is.
    showcase = {
      dsn = "sqlite://" .. showcase,
      readonly = true,
    },
  },
}
