# Running queries

## Three ways to run

| Action | Command | Example mapping |
|---|---|---|
| The statement under the cursor | `:AbcqlQueryRun` | `<leader>Se` |
| The visual selection | `:AbcqlQueryRunSelection` | visual `<leader>Se` |
| Every statement in the buffer | `:AbcqlQueryRunBuffer` | `<leader>SE` |
| Cancel the running query | `:AbcqlQueryCancel` | `<C-c>` in the results panel |

- **Cursor**: the statement on the cursor's line. If the line is blank or a comment, the next
  statement runs.
- **Selection**: a selection holding one statement runs exactly as written. A selection holding
  several runs as a **batch**, like a buffer run.
- **Buffer / batch**: every statement runs in order **on one connection**, so `BEGIN`, `SET @x`,
  `USE` and temporary tables carry from one statement to the next. The batch stops at the first
  error. Every statement that ran is marked green or red in the sign column. The last result, or
  the error, is shown.

Nothing is ever committed for you. When a batch ends with a transaction still open, the server rolls
it back as the connection closes.

### How statements are split

Statements are split on `;`. The splitter knows about quotes, backtick identifiers and `--`, `#`
and `/* */` comments, so a `;` inside a string doesn't split and several statements can share a
line. When the tree-sitter `sql` parser is installed and parses the buffer without errors, its
statement boundaries are used instead (`query.treesitter = false` turns this off).

## Confirmations

A confirmation float appears before a statement runs, depending on the policy:

| `confirm` | Asks for |
|---|---|
| `"writes"` (default) | Statements that write: INSERT/UPDATE/DELETE/REPLACE/DDL… |
| `"always"` | Every statement |
| `"never"` | Nothing (except dangerous statements, below) |

The datasource's `confirm` flag beats `query.confirm`. In the float, `<CR>` runs and `q` / `<Esc>`
cancels. A buffer run asks once for the whole batch.

`readonly` datasources refuse writes before any prompt.

## Dangerous statements

These statements affect every row of a table (or an arbitrary set of rows), so they are **always**
confirmed, whatever the `confirm` policy (`never` included). The reason is in the float's title, for
example `DELETE without WHERE affects every row in orders`. They are also underlined as warnings
while you type.

Flagged:

- `UPDATE` / `DELETE` with no top-level `WHERE`. A WHERE inside a subquery, CTE body, string or
  comment doesn't count, and a leading `WITH` is handled.
- A literal `WHERE 1`, `WHERE 1=1` or `WHERE TRUE`.
- `UPDATE` / `DELETE` with a `LIMIT` but no WHERE, worded `affects up to 5 arbitrary rows`.
- `TRUNCATE`.

Not flagged:

- `DROP`.
- Multi-table UPDATE/DELETE whose target has an inner join with `ON` / `USING` (`JOIN`,
  `INNER JOIN`, `STRAIGHT_JOIN`), since the join already restricts the rows. Comma, `CROSS`,
  `LEFT` / `RIGHT` joins and joins without a condition are still flagged.

When unsure, the lint does not flag. In a buffer run, every dangerous statement is listed, with its
line number, in one prompt shown before anything runs. That prompt replaces the usual batch
prompt, and declining runs nothing. Turn the lint off with `query.lint_dangerous = false`, or per
datasource with `lint_dangerous = false`.

## Row limits

To keep a stray `SELECT * FROM big_table` cheap, a plain top-level SELECT without a `LIMIT` gets
one. See [Results panel → Row limits](./results#row-limits).

## Timeouts and cancelling

- Each statement has `backend.timeout_ms` (default 30 s).
- While a query runs, the results winbar shows `⟳ running 1.2s` and `<C-c> cancel`, a blue bar
  marks the statement, and the previous result stays on screen, dimmed.
- Cancelling kills the backend process. The attempt is still recorded in history.

::: warning Cancel doesn't stop the server
In the default one-shot mode, neither a cancel nor a timeout stops the statement on the server.
The connection just drops. A long UPDATE may still complete and, in autocommit mode, commit. For a
batch, the statements up to and including the one that was running may have been applied. An open
transaction is rolled back. [Persistent sessions](./sessions) send `KILL QUERY` instead.
:::
