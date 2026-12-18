# Configuration loading

## Layers

```mermaid
flowchart LR
  s["setup(opts)<br/>datasources, default"] --> m{{"loader: merge<br/>later wins"}}
  u["~/.config/nvim/abcql/datasources.lua"] --> m
  l[".abcql.lua (cwd)"] --> m
  m --> n["normalize_datasource<br/>expand ${VAR}<br/>tag source / source_path"]
  n --> reg["Database.setup<br/>registry:register_datasource(name, dsn, proxy, secret, opts)"]
  reg --> dsn["dsn.parse_dsn<br/>→ adapter config"]
  dsn --> ds["Datasource objects<br/>(adapter per scheme)"]
```

- Files are read with `vim.secure.read`.
- Each file, and `setup()`, may name a `default`, with the same precedence.
- Flags (`readonly`, `confirm`, `highlight`, `auto_limit`, `lint_dangerous`, `session`,
  `history_rows`) travel through `normalize_datasource`, `get_datasource_configs`,
  `format_datasource_entry`, `editor.read_entry`, `Database.setup` and `register_datasource` onto
  the `Datasource`.
- **Registration doesn't look up keyring secrets.** The adapter resolves them on first use.

## DSN parsing

One rule, in `dsn.split_userinfo`: the authority runs to the first `/`, the userinfo ends at its
**last** `@`, and the user ends at the first `:`. `parse_dsn` percent-decodes user and password,
`set_password` percent-encodes, and `strip_password` / `mask` use the same split.

File schemes (`FILE_SCHEMES`, currently `sqlite`) resolve the path (`~`, relative to cwd) into
`config.path` and set `config.database = "main"`.

## Reload

`:AbcqlDatasourceReload` (`config.reload_datasources`):

1. Closes every persistent session (`Sessions.close_all`, which may ask and may be cancelled).
2. Reloads and re-registers all datasources. The new adapters have no cached keyring passwords.
3. `Tree.reset()` and a UI refresh.

## Editing files: Add / Update

```mermaid
sequenceDiagram
  participant U as User
  participant E as config.editor
  participant S as abcql.secret
  participant L as config.loader
  participant F as abcql.fs

  U->>E: :AbcqlDatasourceAdd local
  E->>U: name, DSN (no password), password (inputsecret), flags
  opt keyring available and chosen
    E->>S: store {service: "abcql", account: "<name>-db-password"}
  end
  E->>L: add_datasource_to_file (insert after `datasources = {`)
  L->>F: write_private (tmp, 0600, fsync, rename)
  L->>L: re-trust file for vim.secure.read
  E->>E: reload datasources, offer to attach
```

`update_datasource_in_file` replaces only the line range found by `find_datasource_entry`, which
matches braces as Lua code (`lex_line` skips short and long strings and comments), so comments and
sibling entries survive.
