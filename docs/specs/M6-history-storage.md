# M6: History storage (optional)

## Goal

Move writing, reading, listing, pruning and clearing of query-history files into the backend. The
backend can then write an entry straight from the result it just produced, instead of handing the
rows to Lua, which re-encodes them and `fsync`s the file on Neovim's main thread.

**This milestone is optional. Measure first** (step 1) and do it only if `History.save` is a
noticeable cost.

## Scope

**In:**

- A new Go package `backend/internal/history` and a one-shot command `abcql-backend history` with
  ops `write`, `read`, `list`, `prune` and `clear`.
- An optional `history` field on `exec` requests (and `serve` exec ops): when present, the backend
  writes the entry after executing and returns its `history_id`.

**Out:**

- History navigation state (`position`, `set_live`, `go_back`/`go_forward`), the picker,
  `rerun`/`insert_into_editor` and the `history_rows` policy decision. These stay in Lua; Lua
  passes the decision in the request.

## Current state

- `history/storage.lua` (243 lines) writes `stdpath("data")/abcql/query_history/<id>.json` with
  `abcql.fs.write_private`: temp file, `0600`, `fsync`, rename, in a `0700` directory. It keeps 1,000
  rows per entry and prunes to 100 entries by listing the directory after every save.
- `History.save` runs on the main thread after every query: `vim.json.encode` of up to 1,000 rows,
  then a synchronous write with `fsync`.
- Ids are `YYYYMMDD_HHMMSS_uuuuuu` in local time, strictly increasing within the Neovim process
  (`last_id` bump).
- Public interface: "a release reads the query history an older 1.x release wrote".

## Design

### Compatibility requirements

- Same directory (Lua passes `stdpath("data") .. "/abcql/query_history"`), same file name and JSON
  shape, same `0700`/`0600` modes, same atomic write. Entries written by either side are readable
  by both during the transition and by older 1.x releases.
- Same truncation (1,000 rows, `truncated`, `original_row_count`), `rows_omitted` when Lua says
  rows are off, and pruning to 100.
- **Ids across processes.** Several backend processes (several buffers) may write at the same
  moment, so the in-process `last_id` bump isn't enough. Create the file with `O_EXCL` on the final
  id (or a lock file) and bump the microseconds on collision, keeping ids strictly increasing.

### `exec` with `history`

```json
"history": { "dir": "...", "query": "<original SQL>", "datasource": "dev", "database": "shop", "rows": true }
```

- The backend writes the entry after the statement finishes, success or error, and adds
  `history_id` to the response (for a batch, one per executed statement, in order).
- A cancelled query kills the process before it can write, so Lua records cancellations with
  `history write` (a small entry with no rows), as today.

## Steps

1. **Measure:** time `History.save` for a 1,000-row, 20-column result on the employees database.
   Do the rest of this milestone only if p95 is above about 10 ms, or if `fsync` stalls are
   noticeable on the machines it runs on.
2. Create `internal/history` and the `history` command, porting `history/storage_spec.lua`.
   Interop test: entries written by Go are read by the current Lua code, and the other way round.
3. Add the `history` field to `exec`/`serve` and switch `query.lua` (single, batch, session paths).
   `History.save` remains for cancellations and refusals only.
4. Delete the Lua storage code that has no callers left, and trim `storage_spec.lua` to an
   integration spec. Update `CLAUDE.md` (history ids and the query lifecycle).

## Tests and acceptance

- Go: format, modes, truncation, pruning, concurrent writers (ids stay unique and increasing).
- Interop: history written by the previous release still shows in `:AbcqlHistoryPick` and steps with
  `<C-o>`/`<C-i>`.
- Measured: no `History.save` cost on the main thread for successful queries.

## Benefits

- No JSON encoding of result rows and no `fsync` on Neovim's main thread after each query.
- The result rows don't travel back into the backend: the process that produced them persists them.
- About 250 Lua lines removed.

## Risks

- This couples history writes to the query process. A crash after executing but before writing
  loses the entry, which can't happen today. That's acceptable for history, but note it in
  `CLAUDE.md`.
- Low payoff if step 1 measures little. In that case close the milestone as "not needed".
