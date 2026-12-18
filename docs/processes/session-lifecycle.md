# Persistent session lifecycle

Opt-in with `query.session = "persistent"` (the datasource `session` flag beats it). MySQL only.
User-facing behaviour is in [Persistent sessions](/guide/sessions).

## Pieces

| Piece | Role |
|---|---|
| `backend/session.go`, `session_mysql.go` | `abcql-backend serve`: one pinned `*sql.Conn`, the request loop, `KILL QUERY`, server-side state |
| `abcql.backend.session` | One process: line framing (`feed`), id matching, `exec` / `exec_sync` / `cancel` / `close`. `Session.start` is the seam specs replace |
| `abcql.db.session` | `bufnr → session` and the policy: `mode`, `refusal` (SQLite), `ensure` (lazy open), `exec`, the winbar segment, `finish_transaction`, `close` / `close_all`, `confirm` |

## Opening

```mermaid
sequenceDiagram
  participant Q as db.query (execute_batch)
  participant S as db.session
  participant P as backend.session
  participant B as abcql-backend serve
  participant DB as MySQL

  Q->>S: exec(bufnr, statements) — after all guards
  S->>S: mode == persistent? refusal? (SQLite → error)
  alt no session for bufnr
    S->>P: Session.start(request)
    P->>B: spawn, first line = connection Request
    B->>DB: open, pin one *sql.Conn
    B->>DB: SELECT CONNECTION_ID()
    B->>DB: probe information_schema.innodb_trx
    alt error 1227 (no PROCESS)
      B-->>P: {error} — session refused
      P-->>Q: error shown, nothing runs
    else ok
      B-->>P: {session: {...}}
    end
  end
  S->>P: {id, op: "exec", statements}
  P->>B: line
  B->>DB: run statements (no context deadline)
  B->>DB: state (waits out innodb_trx's 100 ms cache)
  B-->>P: {id, results..., session: {...}}
  P-->>S: reply
  S->>S: update winbar segment
```

## Rules the server enforces

- **Transaction state comes from the server only**, never from parsing SQL (`mysqlSession.State`).
- **One exec at a time.** The serve loop keeps reading stdin while an exec runs: `cancel` and
  `close` are handled, and another `exec` gets "session busy".
- **No context deadlines on statements.** go-sql-driver closes the socket when a context ends, so
  `timeout_ms` is a timer and `cancel` an op, both sending `KILL QUERY` from a short-lived side
  connection. The connection and any open transaction survive.
- **Never reconnects.** A broken connection, or unreadable state, replies `session_lost` and exits.
  EOF on stdin exits too, and closing the connection makes the server roll back.
- **Nothing ever COMMITs** except a statement the user sends.
- `runStatements` is shared with the one-shot batch.

## Closing

```mermaid
flowchart TD
  trig["BufDelete / BufWipeout<br/>VimLeavePre<br/>attach another datasource<br/>:AbcqlDatasourceReload<br/>:AbcqlSessionClose"] --> tx{state.in_transaction?}
  tx -- no --> close["send close, process exits"]
  tx -- yes --> ask["Sessions.confirm:<br/>Commit / Rollback / Cancel<br/>(default Rollback;<br/>no Cancel when irreversible)"]
  ask -- Commit --> c["COMMIT"] --> close
  ask -- Rollback --> r["ROLLBACK"] --> close
  ask -- Cancel --> keep["keep session,<br/>abort the triggering action"]
```

## Implicit commits

`sqltext.ImplicitCommit` sets the `implicit_commit` fact: the first keyword is BEGIN / START / DDL /
LOCK / GRANT…, or `SET autocommit = 1`, and it isn't on a TEMPORARY table. While the session has a
transaction open, `Query.implicit_commit` forces the confirmation float, as for a dangerous
statement (skipped under `dangerous_confirmed`). A buffer run lists it in its up-front prompt.

## Interaction with other features

- `Follow.preview` (the `K` FK preview) uses the session when a transaction is open, so it sees
  uncommitted rows.
- The tree and the language server never use the session.
