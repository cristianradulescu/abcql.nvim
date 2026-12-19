# Development setup

## Tools

| Tool | Used for |
|---|---|
| Neovim ≥ 0.11 | Running the plugin and the Lua tests |
| Go ≥ 1.26 | Building and testing `abcql-backend` |
| `luacheck` | Lua lint |
| `stylua` | Lua formatting |
| Docker (Compose) | The sample MySQL database |
| Node.js (for docs only) | VitePress |

## Make targets

```sh
make build          # go build backend/ -> bin/abcql-backend, stamped with the version
make version        # print the release version (lua/abcql/version.lua)
make lint           # gofmt -l + go vet on backend/, then luacheck lua/ tests/
make format         # stylua --check .
make format-fix     # stylua .
make check          # lint + format
make test           # go test ./backend/... + the Lua suite + the live MySQL smoke test
make example-db     # regenerate examples/showcase.db (SQLite)
make test-db-up     # start the test MySQL container and load the shop database
make test-db-reset  # rebuild the shop database
make test-db-down   # stop it (ARGS=-v to delete the volume)
make docs-dev       # VitePress dev server for these docs
make docs-build     # build the static docs into docs/.vitepress/dist
```

::: warning Rebuild after backend changes
Run `make build` after every change under `backend/` and after pulling. The Lua side and the
backend share a protocol. The version handshake is cached per Neovim session, so restart Neovim
too.
:::

There's no CI. Verify by hand with `make check && make test`.

## Running the plugin from a checkout

Point your plugin manager at the checkout (for lazy.nvim, `dir = "~/path/to/abcql.nvim"`), run
`make build`, and use `examples/.abcql.lua` against `make test-db-up`. See the
[Quick tour](/guide/quick-tour).

The standalone backend is convenient for checking behaviour without Neovim:

```sh
echo '{"text":"delete from t"}' | bin/abcql-backend analyze | jq
```

## Code style

- **Lua**: 2-space indent, double quotes, always-parenthesized calls, `column_width = 120`,
  `collapse_simple_statement = "Never"`, requires left unsorted (`.stylua.toml`, applied to `lua/`
  and `tests/` only). `luacheck`: `std = "luajit"`, `vim` read-only global, unused-arg warnings
  ignored.
- **Go**: plain `gofmt` + `go vet`. Engine-independent logic goes in `backend/internal/<pkg>`,
  not `package main`.

## Changelog discipline

Every user-visible change (feature, fix, changed default, removal) adds a line under
`## [Unreleased]` in `CHANGELOG.md`, in the same commit, using
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) sections. Refactors, docs-only and
test-only changes don't. A breaking change says so and how to migrate.

When a change adds or removes a capability, update [Feature status](/reference/feature-status) as
well.

## Working on these docs

```sh
cd docs
npm install
npm run dev      # http://localhost:5173
npm run build    # static site in docs/.vitepress/dist
```

Diagrams are Mermaid code blocks (`vitepress-plugin-mermaid`). Pages under `guide/` and
`reference/` are for users. `architecture/`, `processes/` and `development/` are for
contributors.
