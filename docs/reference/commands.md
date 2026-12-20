# Commands

Every command is named `Abcql<Subject><Action>`, so `:AbcqlDatasource<Tab>` lists every datasource
action.

## UI

| Command | Description |
|---|---|
| `:AbcqlUiOpen` | Open the layout: editor and results (the tree is hidden by default) |
| `:AbcqlUiClose` | Close the layout. Buffers abcql created are deleted, your own buffers are kept |
| `:AbcqlResultsToggle` | Hide / show the results panel (keeps its content) |
| `:AbcqlTreeToggle` | Hide / show the datasource tree |

## Query

| Command | Description |
|---|---|
| `:AbcqlQueryRun` | Run the statement under the cursor |
| `:AbcqlQueryRunSelection` | Run the visual selection (several statements run as a batch) |
| `:AbcqlQueryRunBuffer` | Run every statement in the buffer as one batch, stopping at the first error |
| `:AbcqlQueryCancel` | Cancel the running query |

## Session

| Command | Description |
|---|---|
| `:AbcqlTransactionCommit` | `COMMIT` in the buffer's persistent session |
| `:AbcqlTransactionRollback` | `ROLLBACK` in the buffer's persistent session |
| `:AbcqlSessionClose` | Close the buffer's session (asks first when a transaction is open) |

## Datasource

| Command | Description |
|---|---|
| `:AbcqlDatasourceAttach [name]` | Attach a datasource to the current buffer (picker without a name) |
| `:AbcqlDatasourceAdd [local\|user]` | Add a datasource interactively to `.abcql.lua` or the user file |
| `:AbcqlDatasourceUpdate [name]` | Edit a datasource that lives in a config file |
| `:AbcqlDatasourceList` | List every datasource and where it comes from (passwords masked) |
| `:AbcqlDatasourceReload` | Reload the config files, rebuild the tree, forget cached keyring passwords |

## History

| Command | Description |
|---|---|
| `:AbcqlHistoryPick` | Picker: re-run, insert or show a past entry |
| `:AbcqlHistoryBack` | Show the previous entry in the results panel |
| `:AbcqlHistoryForward` | Show the next entry |
| `:AbcqlHistoryInfo` | Number of entries and the current position |
| `:AbcqlHistoryClear` | Delete all history |
| `:AbcqlOutputClear` | Empty the Output tab's query log (history is kept) |

## Schema, export, config

| Command | Description |
|---|---|
| `:AbcqlSchemaRefresh` | Reload the language server's schema cache for the buffer's datasource (starts the server if needed) |
| `:AbcqlExport [format]` | Export the shown results to a file |
| `:AbcqlExportCopy [format]` | Copy the shown results to the clipboard |
| `:AbcqlConfigInit [local\|user]` | Create a template config file |

## Events

| Event | When |
|---|---|
| `User AbcqlDatasourceAttached` | A datasource was attached to a buffer |

## Lua API

These functions are part of the public interface (see [Versioning](/development/releasing#public-interface)):

| Function | Description |
|---|---|
| `require("abcql").setup(opts)` | Configure the plugin |
| `require("abcql").version` | The plugin version string |
| `require("abcql.ui").open()` / `.close()` / `.toggle_tree()` / `.toggle_results()` | Layout |
| `require("abcql.db.query").execute_query_at_cursor()` / `.execute_buffer()` | Run SQL |
| `require("abcql.db").activate_datasource(bufnr, name?)` | Attach a datasource (picker without a name) |
| `require("abcql.history").pick()` | History picker |
| `require("abcql.export").export_current(format, opts?)` | Export (`opts.clipboard = true` to copy) |
