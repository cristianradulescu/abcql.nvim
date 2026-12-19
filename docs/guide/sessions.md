# Persistent sessions

By default every run opens its own connection, so a `BEGIN` or `SET @x = 1` is gone by the next
run. (Statements run together, as a selection or a buffer run, do share one connection.)

**Persistent sessions** keep one connection per SQL buffer across runs. Opt in globally or per
datasource. The datasource flag wins:

```lua
require("abcql").setup({ query = { session = "persistent" } })
-- or
datasources = { dev = { dsn = "mysql://...", session = "persistent" } }
```

To try it, run `make test-db-up` and open `examples/transactions.sql`. Its `shop` datasource is
persistent, and the docker user has the `PROCESS` privilege that sessions need (see below).

## How it behaves

- **One connection per buffer.** Each SQL buffer gets its own `abcql-backend serve` process,
  opened on the buffer's first run. Transactions, `SET @var`, `USE`, `autocommit` and temporary
  tables survive between runs in that buffer. Buffers don't share sessions, and the tree and
  completion use their own connections.
- **MySQL only.** SQLite in persistent mode is refused, because an open write transaction would
  lock the file for everything else.
- **Needs the `PROCESS` privilege.** Whether a transaction is open is read from the server
  (`information_schema.innodb_trx`), never guessed from the SQL. Without the privilege the session
  is refused, and so is the run: abcql doesn't quietly fall back to one-shot. Grant it with
  `GRANT PROCESS ON *.* TO 'user'@'host'`.

## Winbar

The right of the editor's winbar shows the session state:

| Segment | Meaning |
|---|---|
| `session #4812` | A session is open, with its server connection id |
| `● TX open · 3 rows modified` (red) | A transaction is open and has modified 3 rows. `, N locked` is added when rows are locked |
| `autocommit off` | After `SET autocommit = 0` |
| a database name | `USE` moved the session away from the datasource's database |

A bare `BEGIN` with nothing after it doesn't show yet. The server doesn't list a transaction until
it has done something.

## Commands

| Command | Effect |
|---|---|
| `:AbcqlTransactionCommit` | Sends `COMMIT` through the buffer's session |
| `:AbcqlTransactionRollback` | Sends `ROLLBACK` |
| `:AbcqlSessionClose` | Ends the session (asks first if a transaction is open) |

## Implicit commits are confirmed

MySQL silently commits an open transaction before `BEGIN` / `START TRANSACTION`, DDL
(`CREATE`/`ALTER`/`DROP`/`RENAME`/`TRUNCATE`, except on temporary tables), `SET autocommit = 1`,
`LOCK` / `UNLOCK TABLES` and account statements (`GRANT`, `REVOKE`). While a transaction is open,
such a statement always gets the confirmation float, saying that it implicitly commits. A buffer run
lists it in its one up-front prompt.

## Cancel and timeouts keep the session

`<C-c>` / `:AbcqlQueryCancel` and `backend.timeout_ms` interrupt only the running statement, with
`KILL QUERY` sent from a separate connection. The session and any open transaction stay open, and
the error says so.

## It fails safe

abcql never commits on your behalf. The only COMMIT is one you send or choose.

- Closing the connection by any route makes the server roll the transaction back. That includes
  Neovim exiting, crashing or being `kill -9`ed: the pipe closes and the backend exits.
- Before a session with an open transaction goes away, you're asked **Commit / Rollback / Cancel**,
  with **Rollback** as the default. This happens when the buffer is deleted or wiped, before another
  datasource is attached to the buffer, on `:AbcqlDatasourceReload`, on `:AbcqlSessionClose`, and
  when quitting. Where the action can't be undone (quitting, deleting the buffer) there's no
  Cancel.
- The session **never reconnects**. If the connection breaks (`wait_timeout`, `KILL`, a network
  drop, a server restart), the error says the session was lost and the server rolled the
  transaction back, and that variables, `autocommit`, temporary tables and `USE` are gone. The
  statement is not re-run. The next run opens a fresh session.
- TCP keepalive is on, both directly and through a SOCKS proxy.

With a transaction open, the `K` preview of a referenced row runs on the session, so it sees your
uncommitted rows.

Developers: see [Persistent session lifecycle](/processes/session-lifecycle).
