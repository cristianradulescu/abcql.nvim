# Datasources

A **datasource** is a named connection: a DSN (connection string) plus optional flags. A SQL buffer
is attached to one datasource at a time, and different buffers can use different datasources at
once.

## Where datasources are defined

Datasources are merged from three places. When two places define the same name, the later one wins:

1. `require("abcql").setup({ datasources = { ... } })`
2. The **user file**, `~/.config/nvim/abcql/datasources.lua`: your global datasources
3. The **local file**, `.abcql.lua` in Neovim's working directory: per project, highest priority

```lua
-- .abcql.lua
return {
  default = "dev",
  datasources = {
    dev = "mysql://user:password@localhost:3306/myapp_dev",
    test = "mysql://user:password@localhost:3306/myapp_test",
    prod = { dsn = "mysql://user@db:3306/myapp?tls=true", readonly = true },
  },
}
```

::: danger Keep credentials out of git
Add `.abcql.lua` to your `.gitignore`, or keep passwords in the [keyring](#keyring-passwords).
:::

`:AbcqlDatasourceList` shows every datasource and the file it came from.
`:AbcqlDatasourceReload` reads the files again (and rebuilds the tree).

### Creating and editing entries from Neovim

| Command | What it does |
|---|---|
| `:AbcqlConfigInit [local\|user]` | Creates a template `.abcql.lua` (or the user file) |
| `:AbcqlDatasourceAdd [local\|user]` | Asks for the name, the DSN without its password, the password, and optional readonly / always-confirm / SOCKS proxy. Appends the entry, reloads, and offers to attach it to the current buffer |
| `:AbcqlDatasourceUpdate [name]` | A menu to change an entry's DSN, password, readonly, confirm policy or proxy. `Save` rewrites only that entry, so comments and other entries stay as they were |

The password prompt uses `inputsecret()`: the password is not echoed and not saved in the input
history (which ShaDa writes to disk). If a keyring is available you can store the password there.
Otherwise it is percent-encoded into the DSN. Config files are written atomically with mode `0600`.
Only datasources from a config file can be updated, not ones passed to `setup()`.

## DSN syntax

### MySQL

```
mysql://user:password@host:port/database?option=value&...
```

- The password ends at the **last** `@` before the host, so `mysql://user:p@ss@host:3306/db` works
  as written.
- Percent-encode `/`, and to be safe also `?`, `#`, `%` and `:`. For example,
  `mysql://user:pa%2Fss%3F@host:3306/db` has the password `pa/ss?`. The user name is decoded the same
  way. A `%` that isn't followed by two hex digits is kept as it is.
- Query options are passed to the driver.

### SQLite

```lua
datasources = {
  app = "sqlite://data/app.db",          -- relative to Neovim's working directory
  archive = "sqlite:///var/lib/app.db",  -- absolute path (third slash)
  scratch = "sqlite://~/scratch.db",     -- ~ is expanded
},
```

- The file must already exist. A mistyped path is refused instead of creating an empty database.
- Foreign keys are enforced and a 5 s busy timeout is set. DSN options go to the driver, for
  example `sqlite:///app.db?_pragma=journal_mode(WAL)`.
- Tables live in the `main` schema, which is what the tree and completion show as the database.
- Password, keyring and proxy settings don't apply. BLOBs are shown as hex (`0xCAFE`).

### Environment variables

DSNs and proxy strings expand `${VAR_NAME}`:

```lua
datasources = {
  dev = "${DATABASE_URL}",
  staging = "mysql://user:${DB_PASSWORD}@staging:3306/myapp",
},
```

## TLS (MySQL)

Without a `tls` option, MySQL connections use `tls=preferred`: TLS when the server offers it, but
**the server certificate is not verified**, and the connection falls back to plaintext when the
server has no TLS. That only protects against passive sniffing. For production, verify the server:

```lua
prod = { dsn = "mysql://user@db.example.com:3306/myapp?tls=true", secret = { ... } },
```

An explicit `tls=...` always wins, including `tls=false`.

## SOCKS5 proxy

```lua
prod = {
  dsn = "mysql://user:password@db-internal:3306/myapp",
  proxy = "socks5://127.0.0.1:1080", -- e.g. an `ssh -D 1080` tunnel
},
```

The backend dials the proxy itself, so `proxychains4` is not needed. `socks5://host:port` is the
supported form, and `${VAR}` expansion works here too.

## Keyring passwords

On Linux, a password can live in any keyring that implements the freedesktop **Secret Service**
(GNOME Keyring, KDE Wallet, KeePassXC with its Secret Service integration). The backend talks to it
over D-Bus, so no other tool is needed.

1. Store the secret. `:AbcqlDatasourceAdd` / `:AbcqlDatasourceUpdate` can do this for you, or use
   `secret-tool` or a keyring UI with the attributes `service` and `account`:

   ```sh
   secret-tool store --label="abcql prod password" service abcql account prod-db-password
   ```

2. Reference it, with a DSN that has no password:

   ```lua
   prod = {
     dsn = "mysql://user@db-internal:3306/myapp",
     secret = { service = "abcql", account = "prod-db-password" },
   },
   ```

How the lookup behaves:

- The secret is looked up on **first use** (attaching the datasource, or running a query), not at
  startup. It is then kept in memory for the session. `:AbcqlDatasourceReload` forgets it.
- A failed lookup (missing secret, locked keyring) becomes that query's error and is tried again
  on the next run.
- A locked keyring shows its unlock prompt. The whole lookup has 20 seconds, after which the prompt
  is dismissed and a timeout is reported.
- The value is used as stored, except that one trailing newline is dropped
  (`echo pw | secret-tool store` adds one).
- `provider` is optional: `"secret-tool"` (the default) and `"secret-service"` mean the same thing.

## Datasource flags

A datasource written as a table (`{ dsn = ..., ... }`) can carry these flags:

| Flag | Values | Effect |
|---|---|---|
| `readonly` | `true` | Refuses INSERT/UPDATE/DELETE/DDL. Shown as `[readonly]` in the winbar and `RO` in the tree |
| `confirm` | `"always"`, `"writes"`, `"never"` | Overrides `query.confirm` for this datasource |
| `highlight` | a highlight group | Colours the datasource name in the winbar and the tree, e.g. `"DiagnosticError"` for production |
| `auto_limit` | a number, or `false` | Overrides `query.auto_limit` ([Row limits](./results#row-limits)) |
| `lint_dangerous` | `true`, `false` | Overrides `query.lint_dangerous` |
| `session` | `"persistent"`, `"oneshot"` | Overrides `query.session` ([Persistent sessions](./sessions)) |
| `history_rows` | `true`, `false` | `false` keeps result rows out of [history](./history) |
| `proxy` | `socks5://host:port` | [SOCKS5 proxy](#socks5-proxy) |
| `secret` | `{ service, account, provider? }` | [Keyring password](#keyring-passwords) |

```lua
prod = {
  dsn = "mysql://user@db-internal:3306/myapp?tls=true",
  secret = { service = "abcql", account = "prod-db-password" },
  readonly = true,
  confirm = "always",
  highlight = "DiagnosticError",
  history_rows = false,
},
```

## Which datasource a buffer uses

When you run a statement in a buffer with no datasource yet, abcql picks one in this order:

1. A `-- abcql: <name>` comment (or `-- abcql: datasource=<name>`) in the first 10 lines
2. The `default` from `.abcql.lua`, the user file or `setup()` (same precedence as datasources)
3. The datasource you picked most recently in this session (turn off with
   `query.auto_attach = false`)
4. Otherwise a picker opens

Steps 1 and 2 also apply as soon as a SQL buffer is opened. Steps 3 and 4 wait until you run
something. `:AbcqlDatasourceAttach [name]` (tab-completed) attaches one explicitly. See
[Datasource resolution](/processes/datasource-resolution) for the full flow.
