# Export flow

```mermaid
sequenceDiagram
  participant U as User
  participant E as abcql.export
  participant R as export.registry
  participant UI as abcql.ui
  participant A as db.analysis
  participant B as abcql-backend export

  U->>E: export_current(format?, {clipboard?})
  E->>R: formats (backend {op: "list"}, cached once per session)
  opt no format
    E->>U: format picker
  end
  E->>UI: get_visible_results() — rows after sort/filter
  E->>E: slice (cell / row / column scope), keep typed_nulls
  opt insert / update and no display_opts.tables
    E->>A: Analysis.tables(sent SQL)
  end
  opt update
    E->>U: WHERE-column picker (one at a time, [Done])
  end
  E->>B: {format, headers, rows, engine, table, key_columns (0-based), typed_nulls}
  B-->>E: {lines, extension, charwise}
  alt clipboard
    E->>E: set + and unnamed registers (charwise for values)
  else file
    E->>E: write query_YYYYMMDD_HHMMSS.<ext> in cwd
    E->>U: open it?
  end
```

- Cells are strings, with SQL NULL as `vim.NIL` (JSON `null`). Because the request carries
  `typed_nulls`, the text `"NULL"` is exported as text.
- `engine` is the result datasource's `adapter.ENGINE`, which picks the quoting. Without one,
  identifiers are left bare.
- The table for INSERT / UPDATE comes from `display_opts.tables` (the analysed tables of the
  statement shown). History replays and tree browses have none, so they're analysed on export.
- An unknown format name is refused in Lua. A formatter error comes back as
  `Export formatting failed: <message>`.
- The registry's `list` answer is loaded once per session. A failure isn't cached.
