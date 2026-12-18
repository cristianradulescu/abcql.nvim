# Security model

abcql handles database credentials and possibly production data. These are the rules the code
follows.

## Credentials in transit

| Channel | Carries a password? | Notes |
|---|---|---|
| Backend **argv** | Never | Visible in `ps` |
| Backend **environment** | Never | Only `ABCQL_CONNECTION_FILE`, a path |
| Backend **stdin** | Yes | Every one-shot request and the `serve` handshake |
| LSP **messages** | Never | The LSP log records messages at DEBUG |
| LSP **handover file** | Yes | `stdpath("run")/abcql`, `0700` directory, `0600` file, deleted by the server during `initialize` and by Lua on failure, reuse and exit |
| **Temp files** | Never | |
| **Error messages** | Never | Errors never include the DSN |

## Credentials at rest

- **Config files** may hold a password in the DSN (percent-encoded). Files written by abcql are
  written with `abcql.fs.write_private`: a temp file in the same directory, mode `0600`, fsync,
  rename. A symlink's target is replaced.
- **Keyring**: `secret = { service, account }` keeps the password in the Secret Service. It's
  looked up on first use and kept **in memory only** for the session. A failure isn't cached.
- **Input history**: passwords are read with `inputsecret()`, which isn't recorded in history. A
  DSN typed with an inline password is removed from the input history (`Editor.forget_input`),
  because ShaDa writes it to disk.
- **Display**: `:AbcqlDatasourceList` and the editor menus mask passwords (`dsn.mask`).
- **Trust**: config files are read with `vim.secure.read`.

## Keyring transport

`internal/keyring` uses a private session-bus connection (it never autolaunches a bus) and opens a
`dh-ietf1024-sha256-aes128-cbc-pkcs7` session, falling back to `plain` only when the service
answers `NotSupported`. Items are matched by exactly `service` and `account`. Unlock prompts are
dismissed at the 20 s deadline.

## Database transport

- MySQL defaults to `tls=preferred`, which encrypts **without verifying** the server. Recommend
  `tls=true` for anything beyond local development. An explicit `tls` option always wins.
- SOCKS5 is dialed in-process, with TCP keepalive.

## Data at rest: history

Query history stores result rows in plain JSON under `stdpath("data")/abcql/query_history`
(`0700` directory, `0600` files). `history_rows = false` keeps rows out of it per datasource or
globally.

## Writes and transactions

- `readonly` datasources refuse writes before any prompt.
- Dangerous statements are always confirmed.
- abcql **never commits** for the user. Process exit closes the connection, so the server rolls
  back. Persistent sessions ask Commit / Rollback / Cancel (default Rollback) before going away,
  and never reconnect silently.
