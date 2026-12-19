# Testing

`make test` runs three suites in order:

1. **Go**: `go test ./...` in `backend/` (`make test-backend`).
2. **Lua specs**: `PlenaryBustedDirectory tests/` with `tests/minimal_init.lua`.
3. **Live smoke test**: `tests/minimal_test.lua`, headless, against
   `mysql://dbuser:dbpassword@localhost:33060/shop`. It needs `make test-db-up` and a built
   backend.

The Go tests that need a live server run only when `ABCQL_TEST_MYSQL` is set:

```sh
cd backend && ABCQL_TEST_MYSQL=dbuser:dbpassword@127.0.0.1:33060/shop go test ./...
```

## Example databases

`backend/tools/exampledb` generates both example databases from a fixed seed, so a rebuild gives
the same rows:

- `make example-db` writes `examples/showcase.db` (SQLite: 150 tables, 4 views, the 30-column
  `wide_everything`). The file is committed. Regenerate it after changing the generator; the
  generator's test fails when the committed file is out of date, or when it grows past 512 KiB.
- `make test-db-up` loads `shop` into the docker MySQL server (see `docker/README.md`) and grants
  `dbuser` `PROCESS`, which persistent sessions need. Bump `shopVersion` when you change its schema
  or data, so existing servers rebuild; `make test-db-reset` rebuilds by hand.

## Lua specs

- Live under `tests/abcql/`, mirroring `lua/abcql/` (`lua/abcql/db/query.lua` ↔
  `tests/abcql/db/query_spec.lua`). Not every module has a spec yet.
- `tests/minimal_init.lua` clones `nvim-lua/plenary.nvim` to `/tmp/plenary.nvim` if it's missing
  (or set `PLENARY_DIR`), and sets `shadafile=NONE` because specs type into the input history.
- `tests/abcql/ui/init_spec.lua` exercises the real window layout headlessly, which catches
  regressions such as a panel that can't be shown again, without a database.

Run one spec file. Keep the `minimal_init` option, otherwise the child Neovim loads your real
config and ShaDa:

```sh
nvim --headless --noplugin -u tests/minimal_init.lua \
  -c "PlenaryBustedDirectory tests/abcql/db/adapter/mysql_spec.lua { minimal_init = 'tests/minimal_init.lua' }"
```

### Conventions

- Reset the module cache between tests: `package.loaded["abcql.config"] = nil`.
- Replace `vim.notify` with a no-op in `before_each` and restore it in `after_each`.
- No snapshot tests and no fixture files.
- DB-facing modules (`abcql.backend`, the adapters) are tested by **stubbing `vim.system`**, never
  by running the real binary. Specs that stub one spawn also stub `Backend.ensure_compatible`.
- Specs that go through `abcql.db.analysis` use `tests/helpers/fake_analyze.lua` in place of
  `Backend.call_sync`.
- Persistent-session specs replace `Session.start`.
- Call `History.flush` before reading history files or deleting the directory.

## Go tests

- Plain `backend/*_test.go` and `backend/internal/*/…_test.go`, with no mocking library.
- The language-server feature logic was ported from the former Lua server together with its spec
  cases, which are now Go tests.
- The keyring tests run a fake Secret Service on a private `dbus-daemon` and are skipped when
  there isn't one. `ABCQL_TEST_KEYRING=1` runs `TestLiveKeyring` against your session keyring.
