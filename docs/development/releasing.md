# Versioning & releases

## One version

The plugin and `abcql-backend` share one [Semantic Versioning](https://semver.org) version, kept in
`lua/abcql/version.lua` as a single `return "X.Y.Z"` line:

- The Makefile's `VERSION` reads it with `sed`, and `make build` passes it as
  `-ldflags "-X main.version=..."`.
- `require("abcql").version` exposes it.
- `:checkhealth abcql` warns when `abcql-backend version` reports anything else (`dev` means a
  plain `go build`).
- The runtime handshake (`Backend.ensure_compatible`) refuses a binary from another release.

Between releases, `main` keeps the last release's version. The check therefore catches a binary
from another release, not one from an older commit of the same release.

## Public interface

What a minor or patch release won't break:

- the `:Abcql*` commands and their arguments
- `setup()` options, the config files (`.abcql.lua`, `datasources.lua`), DSN syntax and
  datasource flags
- the default keys in the results panel and the tree, the `Abcql*` highlight groups, and the
  `User AbcqlDatasourceAttached` event
- the Lua functions in the installation example: `require("abcql").setup` and `.version`,
  `abcql.ui` `open` / `close` / `toggle_tree` / `toggle_results`, `abcql.db.query`
  `execute_query_at_cursor` / `execute_buffer`, `abcql.db` `activate_datasource`, `abcql.history`
  `pick` and `abcql.export` `export_current`
- the `abcql-backend` CLI (`exec`, `serve`, `version`) and its JSON protocol
- data on disk: a release reads the query history an older 1.x release wrote

Any other `abcql.*` module is internal and may change in any release.

| Bump | When |
|---|---|
| Major (`3.0.0`) | Something above stops working as before. The changelog has upgrade notes |
| Minor (`2.2.0`) | New features, options, commands or export formats. Existing configs keep working |
| Patch (`2.1.1`) | Bug fixes only |

## Releasing `X.Y.Z`

1. In `CHANGELOG.md`, rename `## [Unreleased]` to `## [X.Y.Z] - YYYY-MM-DD`, add a new empty
   `## [Unreleased]` above it, and update the link references at the bottom (`[Unreleased]`
   compares `vX.Y.Z...HEAD`, `[X.Y.Z]` points at the tag).
2. Set `lua/abcql/version.lua` to `"X.Y.Z"`.
3. Update the version at the top of [Feature status](/reference/feature-status).
4. Run `make check && make test`, commit as `Release vX.Y.Z`, then
   `git tag -a vX.Y.Z -m "abcql.nvim X.Y.Z"` and push the commit and the tag.
