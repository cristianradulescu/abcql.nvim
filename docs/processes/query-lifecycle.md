# Query lifecycle

What happens between pressing `<leader>Se` and seeing a result.

## Entry points

`abcql.db.query` has three entry points. Each **analyses once, before any prompt**, using the
attached datasource's auto-LIMIT (or the configured one). A blank cursor line or an empty buffer
therefore never asks you to pick a datasource.

| Entry point | Input | Then |
|---|---|---|
| `execute_query_at_cursor` | The buffer with the cursor (`cursor_index`) | `Query.run` |
| `execute_selection` | The selection's text (leading blank lines trimmed and counted, so line numbers match the buffer) | `Query.run` for one statement, `run_batch` for several |
| `execute_buffer` | The whole buffer | `run_batch` |

All three go through `Database.ensure_datasource` (see
[Datasource resolution](./datasource-resolution)).

## Single statement: `Query.run`

```mermaid
sequenceDiagram
  autonumber
  participant U as User
  participant Q as db.query
  participant A as db.analysis
  participant BE as abcql-backend
  participant UI as abcql.ui
  participant H as abcql.history

  U->>Q: execute_query_at_cursor()
  Q->>Q: split_treesitter (if parser + clean tree)
  Q->>A: run{text|statements, cursor, auto_limit}
  A->>BE: analyze (≤ 2 s)
  BE-->>A: AnalyzedStatement[]
  Q->>Q: ensure_datasource(bufnr)
  Q->>Q: Query.run(sql, ds, {analysis})
  Note over Q: reuse analysis only if it is of exactly this SQL<br/>with this datasource's auto-LIMIT
  Q->>Q: readonly guard (refuse writes)
  alt confirm policy / dangerous / implicit commit
    Q->>U: confirmation float
    U-->>Q: <CR> run / q cancel
  end
  Q->>UI: set_running (winbar timer)
  Q->>BE: exec {limit.sql, max_rows} via execute_batch<br/>(one-shot, or the buffer's session)
  BE-->>Q: Response
  Q->>Q: to_query_result → Nulls.apply (typed NULLs)
  Q->>H: save → history_id
  Q->>UI: display(result, {sent_query, tables, history_id})
  opt schema_change and success
    Q->>Q: after_schema_change → LSP refresh
  end
```

### The guards, in order

1. **Readonly**: a datasource with `readonly = true` refuses any statement where `is_write` is
   true.
2. **Confirmation**: the policy is the datasource `confirm`, else `query.confirm` (default
   `writes`). A dangerous statement **always** gets the float, with the reason in its title,
   whatever the policy or `opts.confirm`, unless `opts.dangerous_confirmed` is set. In a
   persistent session with an open transaction, an `implicit_commit` statement gets the float too.
3. **Auto-LIMIT**: the analysed `limit.sql` is what's sent. When the statement ends up with a
   top-level LIMIT, `max_rows` is sent as `0`.
4. **Session or one-shot**: `Query.execute_batch` picks the buffer's session or a one-shot backend
   process **after** every guard. A refused session is shown as the error; it never silently
   falls back to a one-shot run.

`Backend.invoke` returns the `vim.system` handle, which `Query.cancel` kills (reported as
`Query cancelled`).

## Batches: `run_batch`

Used by `execute_buffer` and multi-statement selections.

```mermaid
flowchart TD
  start([analysed statements]) --> ro{any write<br/>on a readonly ds?}
  ro -- yes --> refuse([refuse, nothing runs])
  ro -- no --> lim["Analysis.with_limit<br/>(re-analyse if auto-LIMIT differs)"]
  lim --> danger{any dangerous /<br/>implicit commit?}
  danger -- yes --> prompt1["one up-front prompt<br/>listing them with line numbers"]
  danger -- no --> policy{policy asks?}
  policy -- yes --> prompt2["batch confirmation"]
  policy -- no --> send
  prompt1 -- run --> send
  prompt2 -- run --> send
  prompt1 -- cancel --> none([nothing runs])
  prompt2 -- cancel --> none
  send["one exec request<br/>statements: [{sql, max_rows}]<br/>built once (proxy errors reported once)"] --> be["backend: one *sql.Conn,<br/>in order, stop at first error"]
  be --> map["map response:<br/>save each executed statement to history<br/>mark each ran statement ok / error"]
  map --> show["display the last result<br/>(or the failing error)<br/>sent_query = whole batch"]
  show --> sc["after_schema_change per executed statement"]
```

- A failure comes back as `results` (the statements that succeeded) plus `error` and
  `failed_index`. `parse_result` returns that whole response, not just an error string.
- If the error doesn't say which statement failed, `after_schema_change` runs for every
  statement.
- **Cancelling** kills the process, so no partial results arrive. The error becomes "Query
  cancelled; statements up to and including the one that was running may have been applied".
- Timeout errors carry a note that the server may still finish the statement.

## Statement splitting

1. If the tree-sitter `sql` parser is installed, `query.treesitter` is on and the tree has **no
   errors**, `Statements.split_treesitter` slices the buffer by node columns in Lua and sends the
   statements pre-split. The backend is cgo-free, so it can't run tree-sitter itself.
2. Otherwise the backend's `sqltext.Scan` splits `text`. It understands quotes, backtick
   identifiers and `--` / `#` / `/* */` comments.

Positions are byte offsets. `start_col` is the 0-based byte column of the first token after leading
comments.

## Display

- `UI.display` sets the current result, resets the view (sort and filters), returns to the Result
  tab and renders.
- The live result is kept in `state.live_result` and registered with `History.set_live(id)`. While
  that entry is the newest, history navigation skips it, so the first step back shows an older
  query.
- `ui.status` marks the lines of each statement that ran: green (ok) or red (error).
