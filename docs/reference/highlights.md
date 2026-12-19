# Highlight groups

Every group is defined with `default = true` and links to a standard group, so it follows your
colorscheme. Override any of them in your config, and they're redefined after `:colorscheme`.

```lua
vim.api.nvim_set_hl(0, "AbcqlNull", { fg = "#7f849c", italic = true })
```

## Results table

| Group | Default | Used for |
|---|---|---|
| `AbcqlHeader` | bold | Column headers |
| `AbcqlHeaderSeparator` | `Comment` | The rule under the header |
| `AbcqlBorder` | `Comment` | Cell borders (`table_style = "boxed"`), winbar separators |
| `AbcqlHeaderSorted` | `Function` | The sorted column's header and its ▲ / ▼ |
| `AbcqlFilterMark` | `DiagnosticWarn` | `≈` in front of a filtered column's header, and in its winbar chip |
| `AbcqlColumnType` | `Comment` | The row of column types under the header |
| `AbcqlHint` / `AbcqlHintKey` | `Comment` / `Special` | "N rows hidden by the filter" under the table, and its keys |
| `AbcqlStickyHeader` / `AbcqlStickyBorder` / `AbcqlStickyHeaderSorted` / `AbcqlStickyFilterMark` | derived | The pinned header: the header's groups underlined in the rule's colour |
| `AbcqlRowNumber` | `LineNr` | Row-number gutter |
| `AbcqlRowEven` / `AbcqlRowOdd` | empty | Row stripes. Give `AbcqlRowOdd` a background to get stripes back |
| `AbcqlNull` | `Comment` | SQL NULL |
| `AbcqlNumber` | `Number` | Numeric values |
| `AbcqlString` | `String` | Text values |
| `AbcqlBoolean` | `Boolean` | Boolean-looking values |
| `AbcqlDate` | `Type` | Dates and datetimes |
| `AbcqlBinary` | `Special` | Binary values (`0x…`) |
| `AbcqlFooter` | `Comment` | Summary text |
| `AbcqlRowCount` | `Number` | Row count |
| `AbcqlDuration` | `String` | Duration |
| `AbcqlSuccess` / `AbcqlError` / `AbcqlWarning` | `DiagnosticOk` / `DiagnosticError` / `DiagnosticWarn` | Outcome messages |
| `AbcqlQueryLabel` | `Title` | Labels in the Output tab |

## Winbars

| Group | Default | Used for |
|---|---|---|
| `AbcqlWinbarLabel` | `Title` | The `abcql` label |
| `AbcqlTabActive` / `AbcqlTabInactive` | `PmenuSel` / `Comment` | Result / Output tabs |
| `AbcqlDatasource` | `Function` | Datasource name (unless the datasource sets `highlight`) |
| `AbcqlReadonly` | `DiagnosticWarn` | `[readonly]` |
| `AbcqlTransaction` | `ErrorMsg` | `● TX open` chip on the editor winbar |
| `AbcqlChip` | `CursorLine` | Background of the results winbar chips. Text inside a chip uses `AbcqlChip<Name>`, derived from `Abcql<Name>`'s colour on this background (re-derived after `:colorscheme`) |
| `AbcqlRunning` | `DiagnosticInfo` | Running timer |
| `AbcqlTruncated` | `DiagnosticWarn` | `auto LIMIT` / `max_rows` hint when the result may be partial |

## Run markers (editor)

| Group | Default | Used for |
|---|---|---|
| `AbcqlRunOkSign` / `AbcqlRunErrorSign` | `DiagnosticOk` / `DiagnosticError` | `run_marker = "sign"`: sign-column bar and line numbers |
| `AbcqlRunOk` / `AbcqlRunError` | `DiffAdd` / `DiffDelete` | `run_marker = "line"`: line background |

## Tree

| Group | Default | Used for |
|---|---|---|
| `AbcqlTreeTitle` | `Title` | Panel title |
| `AbcqlTreeIcon` | `Special` | Node icons |
| `AbcqlTreeType` | `Comment` | `(none)` under an empty node, the `keys & indexes` label |
| `AbcqlTreeMeta` | `Comment` | The right-aligned metadata column: counts, column types, `view`, engine |
| `AbcqlTreeReadonly` | derived | `RO` badge: `AbcqlReadonly`'s colour as background |
| `AbcqlTreeActive` | `Function` | The datasource attached to the editor buffer |
