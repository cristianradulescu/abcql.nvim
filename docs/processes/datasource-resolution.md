# Datasource resolution

Each SQL buffer is attached to at most one datasource (`Database.buffer_datasources[bufnr]`).

## When a buffer opens

A `FileType sql` autocmd (`Database.attach_on_open`) attaches **only** from steps 1 and 2 below.
The last-used and picker fallbacks wait until something runs.

## When a query runs: `Database.ensure_datasource`

```mermaid
flowchart TD
  q([query runs]) --> att{buffer already<br/>attached?}
  att -- yes --> use([use it])
  att -- no --> c{"-- abcql: &lt;name&gt;<br/>in first 10 lines?"}
  c -- yes --> attach
  c -- no --> d{"default configured?<br/>(.abcql.lua > user file > setup)"}
  d -- yes --> attach
  d -- no --> l{"query.auto_attach and<br/>a datasource picked this session?"}
  l -- yes --> attach
  l -- no --> p["vim.ui.select picker"]
  p -- chosen --> attach
  p -- cancelled --> stop([nothing runs])
  attach["Database.attach_datasource"] --> use
```

## What attaching does

`Database.attach_datasource(bufnr, name, callback)`:

1. If the buffer is attached to **another** datasource, closes its persistent session first
   (asking Commit / Rollback / Cancel when a transaction is open). Cancelling stops the attach.
2. Records `bufnr → datasource` and remembers it as the last used datasource (for
   `query.auto_attach`).
3. Sets the editor winbar and keeps it on `BufWinEnter`. The mapping is dropped on
   `BufDelete` / `BufWipeout`.
4. Fires `User AbcqlDatasourceAttached`. The tree listens to mark the active datasource.
5. Starts or reuses the datasource's language-server client and attaches the buffer.

`:AbcqlDatasourceAttach [name]` and `require("abcql.db").activate_datasource(bufnr, name?)` attach
explicitly.
