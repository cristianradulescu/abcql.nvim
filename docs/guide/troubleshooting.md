# Troubleshooting

## Start with the healthcheck

```vim
:checkhealth abcql
```

It checks:

- `abcql-backend` is present, runs, and was built from the same version as the plugin
- whether the optional tree-sitter `sql` parser is installed
- the structure of your datasource config
- whether a keyring (Secret Service) is available, the `secret` entries, and their lookup

## Common problems

### `abcql-backend is <x>, abcql.nvim is <y>: run "make build"`

The binary comes from a different release than the Lua code, usually because the plugin was updated
without rebuilding. Run `make build` in the plugin directory (lazy.nvim's `build = "make build"`
does this for you), then **restart Neovim**: the check is cached for the session. A binary built
with a plain `go build` reports `dev`, which is accepted with a one-time notice.

### Nothing happens when I run a query

- Is a datasource attached? The editor winbar shows it. If not, attach one with
  `:AbcqlDatasourceAttach`.
- Is the cursor on a blank line at the end of the file? A cursor run takes the statement on the
  line, or the next one, and there may not be one.

### "No language server is running" / no completion

The language server starts when a datasource is attached. Check `:LspInfo` for `abcql-lsp`. Until
the schema has loaded, only keywords are offered. Run `:AbcqlSchemaRefresh` to (re)load it.

### The session is refused

Persistent sessions need MySQL and the `PROCESS` privilege. See
[Persistent sessions](./sessions#how-it-behaves).

### Keyring lookup times out

The keyring is probably locked and its unlock prompt wasn't answered within 20 s. Unlock it and
run again: failures are not cached.

### My `SELECT` returned exactly 1000 rows

That's the auto-LIMIT. Write your own `LIMIT`, or change `query.auto_limit` / `query.max_rows`.
See [Row limits](./results#row-limits).

## Testing against a known database

`make test-db-up` starts the sample MySQL database used throughout these docs. See the
[Quick tour](./quick-tour).
