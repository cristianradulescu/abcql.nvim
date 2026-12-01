# M1: SQL analysis in Go

## Goal

Make the backend the only implementation of SQL text analysis on the query-run path: splitting
statements, classifying them, the dangerous-statement lint, implicit-commit detection, auto-LIMIT
and table-name extraction. Lua asks the backend for the facts and keeps the policy (which prompt
to show, whether readonly refuses).

## Scope

**In:**

- A new Go package `backend/internal/sqltext` that ports:
  - `abcql.db.statements`: `skip_literal`, `strip_leading_comments`, `scan`, `first_keyword`,
    `is_write`, `implicit_commit`, `is_blank`, `at_line`, `dangerous` (with `top_level_tokens`,
    `table_name_at`, `has_inner_join`)
  - `abcql.db.limit`: tokenize, `analyse`, `has_limit`, `apply`
  - `Parser.extract_table_names` from `abcql.lsp.parser` (the export context needs it)
- A one-shot command `abcql-backend analyze`.
- Go's own Exec-vs-Query decision (`isWriteQuery` in `exec.go`) switches to `sqltext`.
- Lua's query-run path (`lua/abcql/db/query.lua`) and the export context use `analyze`.

**Out:**

- The in-process LSP. It keeps using the Lua scanner and lint until M3 (see "Transitional code").
- Tree-sitter splitting (`query.treesitter`). It stays in Lua (see "Decisions").
- Confirmation policy, readonly refusal and prompts. These stay in Lua.

## Current state

- `lua/abcql/db/statements.lua` (514 lines) and `lua/abcql/db/limit.lua` (226 lines) hold the logic.
  Their specs are `tests/abcql/db/statements_spec.lua` (251 lines) and
  `tests/abcql/db/limit_spec.lua` (211 lines).
- `query.lua` calls into them about 15 times: `get_statements`, `at_line`, `is_write`, `dangerous`,
  `implicit_commit`, `is_blank`, `first_keyword`, `Limit.apply`, `Limit.for_datasource`.
- `backend/exec.go` decides between Exec and Query with the regex
  `(?i)^\s*(INSERT|UPDATE|DELETE|REPLACE)\b`, which doesn't skip leading comments. That is a second
  classifier that disagrees with Lua's `is_write`.
- `export/init.lua` `source_context()` calls `Parser.extract_table_names` on the sent query.

## Design

### `abcql-backend analyze`

Request:

```json
{
  "text": "select ...;\nupdate t set a = 1;",
  "cursor": { "line": 2, "col": 0 },
  "auto_limit": 1000,
  "statements": null
}
```

- `text`: the buffer or the selection. The backend splits it with `sqltext.Scan`.
- `statements` (optional): pre-split statements `[{text, start_line, start_col, end_line}]`, used
  when Lua split with tree-sitter. When present, `text` is ignored for splitting.
- `cursor` (optional): 1-indexed line and 0-based byte column. The response's `cursor_index` uses
  `at_line` semantics: the statement under the cursor, or on a blank line the next statement.
- `auto_limit`: resolved by Lua (`Limit.for_datasource`). `0` disables it.

Response:

```json
{
  "statements": [
    {
      "text": "update t set a = 1",
      "start_line": 2, "start_col": 0, "end_line": 2,
      "first_keyword": "UPDATE",
      "is_write": true,
      "schema_change": false,
      "implicit_commit": null,
      "dangerous": { "keyword": "UPDATE", "table": "t", "pos": 1,
                     "message": "UPDATE without WHERE affects every row in t" },
      "limit": { "status": null, "sql": "update t set a = 1" },
      "tables": ["t"]
    }
  ],
  "cursor_index": 0
}
```

- Positions are **byte** offsets with the same base as today (`pos` is 1-indexed within the
  statement, `start_col` 0-based). Go must index bytes, not runes.
- `limit.status` is `"added"`, `"explicit"` or `null`. `limit.sql` is the SQL to send.
- `schema_change` is true for CREATE/ALTER/DROP/RENAME, which drives `Query.after_schema_change`.
- An empty `statements` array means the input was blank (replaces `is_blank`).

### Lua

- `Query.run`, `execute_query_at_cursor`, `execute_selection`, `execute_buffer`/`run_batch` call
  `Backend.call_sync("analyze", ...)` once, before any prompt. A failure (timeout 2 s, stale binary)
  becomes the query's error, as a backend error does today.
- Every statement's facts come from the response. Readonly, confirm, dangerous and implicit-commit
  *decisions* stay in `query.lua` unchanged.
- `display_opts` carries the analyzed `tables` of the statement that ran.
  `export/init.lua source_context()` reads them, and calls `analyze` only for history entries
  replayed from disk.
- `limit.lua` keeps only `for_datasource` (config resolution).

### Transitional code (removed by M3)

The in-process LSP (`lsp/server.lua`) calls `Statements.scan`, `skip_literal`,
`strip_leading_comments` and `dangerous` synchronously inside request handlers. Spawning a process
there would add latency to every completion. Those functions stay in `statements.lua`, marked
`-- LSP-only: removed when the language server moves to Go (M3)`. The Lua parity spec for them
stays too. Go and Lua must agree on the shared spec cases until M3 deletes the Lua copy.

## Decisions

1. **Tree-sitter splitting stays in Lua (recommended).** The backend is cgo-free (pure-Go SQLite),
   so it can't use tree-sitter. Lua keeps `split_with_treesitter` and sends its result as
   `statements`, and the scanner fallback moves to Go. `query.treesitter` is a public setup option,
   so removing it would need a major release. Revisit after M3: if the Go scanner proves
   sufficient, deprecate the option in a minor release and remove it in 2.0.
2. **Synchronous call before prompting.** Analysis must finish before the confirmation float, as
   today. Expected cost is one process spawn (a few ms). Target p95 < 15 ms for a 1,000-line
   buffer, measured in step 7.

## Steps

1. Create `internal/sqltext` with the tokenizer/`SkipLiteral` and `Scan`. Port every
   `statements_spec.lua` case for `scan`, `skip_literal` and `strip_leading_comments` into table
   tests.
2. Add classification (`FirstKeyword`, `IsWrite`, `ImplicitCommit`, `IsBlank`, `AtLine`,
   `SchemaChange`) and `Dangerous`, porting the remaining `statements_spec.lua` cases.
3. Add auto-LIMIT (`AnalyseLimit`, `ApplyLimit`), porting `limit_spec.lua`.
4. Add `TableNames`, porting the `extract_table_names` cases from `parser_spec.lua`.
5. Add the `analyze` command and its JSON tests.
6. Replace `isWriteQuery` in `exec.go` with `sqltext` (Exec for INSERT/UPDATE/DELETE/REPLACE after
   skipping comments and parentheses). Add a test for a statement with a leading comment.
7. Switch `query.lua` and the export context to `analyze`. Update `query_spec.lua` and
   `export/init_spec.lua` to stub `Backend.call`. Measure the latency target.
8. Delete what has no callers left: `limit.lua` except `for_datasource`, and `is_write`,
   `implicit_commit`, `is_blank`, `at_line` and `first_keyword` from `statements.lua` unless the
   LSP still uses them. Mark the LSP-only remainder. Update `CLAUDE.md` ("Query lifecycle").

## Tests and acceptance

- All ported cases pass in Go, and the transitional Lua spec still passes.
- `tests/minimal_test.lua` (live MySQL) passes, including auto-LIMIT and a buffer run.
- Manual check:
  - UPDATE without WHERE still prompts with the same title.
  - A buffer run lists dangerous statements up front.
  - `-- abcql:` overrides still work.
  - The winbar `auto LIMIT` hint still appears.

## Benefits

- One classifier: the Go Exec/Query choice and the Lua confirm/readonly checks agree by
  construction.
- About 300 Lua lines removed now, and the rest of `statements.lua` in M3.
- The trickiest parsing (quotes, comments, top-level token walk, LIMIT insertion point) is covered
  by fast Go table tests instead of a headless Neovim run.
- Prerequisite for M3 (the LSP reuses `sqltext`) and M4 (exports reuse `TableNames`).

## Behavior changes

- A statement starting with a comment (for example a selection `-- fix\nUPDATE ...`) is run with
  Exec, so its affected-row count is reported. Verify the current behavior while porting, and add a
  CHANGELOG *Fixed* line if it differed.
- Nothing else is intended. Any other difference found while porting is a bug in the port.
