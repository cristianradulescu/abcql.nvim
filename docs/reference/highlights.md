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
| `AbcqlStickyHeader` / `AbcqlStickyBorder` | derived | The pinned header: `AbcqlHeader` / `AbcqlBorder` underlined in the rule's colour |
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
| `AbcqlTransaction` | `ErrorMsg` | `TX ●` open-transaction marker |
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
| `AbcqlTreeType` | `Comment` | Column types and counts |
| `AbcqlTreeActive` | `Function` | The datasource attached to the editor buffer |
