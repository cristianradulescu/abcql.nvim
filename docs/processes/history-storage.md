# History storage

## On disk

```
stdpath("data")/abcql/query_history/      (0700)
├── 20261219_101500_123456.json            entry: result without rows, rows_file = true
├── 20261219_101502_654321.json            an error, or a rows_omitted result: one file only
└── rows/
    └── 20261219_101500_123456.json        the rows
```

- **Entry ids** are `YYYYMMDD_HHMMSS_<microseconds>`. The index orders by id, so ids must keep
  increasing.
- The rows file is **written first**. `read_entry(id, { rows = false })` skips it, which is how the
  picker lists entries cheaply.
- `delete_entry` / `prune` remove an entry with its rows file. `clear_all` deletes the whole
  `rows/` directory.
- Older releases' entries (inline rows, no `rows_file`) are read as they are.
- The newest 100 entries are kept (`MAX_HISTORY_ENTRIES`).

## Saving

```mermaid
sequenceDiagram
  participant Q as db.query
  participant H as History.save
  participant S as Storage
  participant T as libuv thread pool

  Q->>H: save(query, result, datasource)
  alt history_rows = false
    H->>H: copy with rows = {}, rows_omitted = true
  end
  H->>H: vim.json.encode (main thread, ~1 ms per 1,000 rows)
  H->>S: write_entry_async(id, entry)
  S->>S: pending[id] = entry (readable at once)
  H-->>Q: id
  S->>T: write_private_async: tmp, 0600, fsync, rename (rows, then entry)
  T-->>S: done
  S->>S: drop from pending, prune
  Note over S: a failed write is notified and drops the entry
```

- `vim.json.encode` is used rather than `vim.fn.json_encode`, which is about 5× slower on 1,000
  rows and decodes to the same table.
- `read_entry` / `list_entries` serve `pending`, so a just-saved entry is visible immediately.
- `clear_all` and `VimLeavePre` wait for pending writes (`Storage.flush`). Specs call
  `History.flush` before reading files.
- A crash in the few milliseconds between save and write loses that entry. That's accepted for
  history.

## Reading and replay

- `Storage.read_entry` runs `Nulls.ensure` so old, untyped results get the legacy NULL rule.
- `UI.history_back` / `history_forward` replay entries into the results buffer. The live entry is
  skipped while it's the newest.
- `History.pick` lists `get_recent` summaries (read without rows) and passes `preview_item`: one
  scratch buffer per entry (`History.preview_lines`), its `filetype=sql` set with `noautocmd` so
  no FileType autocmds fire, deleted after the choice.
