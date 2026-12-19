# Architecture overview

abcql.nvim is split into two programs that ship from one repository and share one version:

- **The Lua plugin** (`lua/abcql/`, `plugin/`, `ftplugin/`) runs inside Neovim. It owns the UI,
  configuration, policy (confirmations, readonly, datasource resolution) and orchestration.
- **`abcql-backend`** (`backend/`, its own Go module) is the only thing that opens database
  connections. It also hosts every piece of engine-independent logic that used to be Lua: SQL text
  analysis, introspection, export formatting, keyring access and the language server.

## Component diagram

```mermaid
flowchart LR
  subgraph nvim["Neovim"]
    direction TB
    cmds["plugin/abcql.lua<br/>:Abcql* commands"]
    ft["ftplugin/sql.lua"]
    subgraph lua["lua/abcql"]
      config["config<br/>loader · editor"]
      db["db<br/>query · analysis · session<br/>adapter · connection"]
      ui["ui<br/>results · tree · view"]
      hist["history<br/>storage"]
      exp["export"]
      lspc["lsp (client glue)"]
      backend["backend<br/>call · invoke · session"]
    end
    lspclient["vim.lsp client<br/>abcql-lsp"]
  end

  subgraph be["abcql-backend (Go)"]
    direction TB
    exec["exec"]
    serve["serve"]
    analyze["analyze"]
    schema["schema"]
    export["export"]
    secret["secret"]
    lsp["lsp"]
  end

  mysql[(MySQL)]
  sqlite[(SQLite file)]
  keyring[[Secret Service<br/>D-Bus]]
  disk[(history JSON<br/>config files)]

  cmds --> db & ui & hist & exp
  ft --> db
  db --> backend
  exp --> backend
  config --> backend
  backend -- "stdin JSON / stdout JSON<br/>one process per call" --> exec & analyze & schema & export & secret
  backend -- "line-delimited JSON<br/>one process per buffer" --> serve
  lspc --> lspclient
  lspclient -- "LSP over stdio<br/>one process per datasource" --> lsp
  exec & serve & schema & lsp --> mysql & sqlite
  secret --> keyring
  hist --> disk
  config --> disk
```

## Design principles

### One-shot processes, no daemon

Most backend work is a **one-shot subprocess per operation**: Lua writes a JSON request to the
process's stdin and reads one JSON response from its stdout (`Backend.call`, through
`vim.system`). There is no connection pooling across runs and no long-running service to manage.

Two exceptions are deliberately long-lived:

| Process | Lifetime | Why |
|---|---|---|
| `abcql-backend serve` | One per SQL buffer, opt-in | Keeps a connection so transactions and session variables survive between runs. See [Persistent sessions](/guide/sessions) |
| `abcql-backend lsp` | One per datasource | Holds the schema cache and answers completion off the editor's main thread |

### The backend holds the knowledge, Lua holds the policy

The backend answers **facts**: "this statement writes", "this one is dangerous because…", "this is
the LIMIT-ed SQL", "these are the tables". Lua decides **what to do** with them: prompt, refuse,
run, display. Every fact derives from the statement text alone, so Lua and the language server
classify statements the same way.

### Credentials never touch argv, the environment or logs

Passwords travel over stdin pipes, or through a `0600` handover file that the language server
deletes on startup. DSNs are never included in error messages. See
[Security model](./security).

### Fail safe

Nothing in the code ever sends `COMMIT` on its own. Closing a connection (the process exiting) makes
the server roll back an open transaction. A persistent session never reconnects silently. A
backend binary from another release is refused outright.

### Buffer-scoped state

Each SQL buffer has its own attached datasource (`Database.buffer_datasources`) and, optionally,
its own session. The UI layout is a single module-level state: one editor + results + tree layout
per Neovim instance.

## Repository layout

```
abcql.nvim/
├── plugin/abcql.lua        # registers every :Abcql* command (guarded by vim.g.loaded_abcql)
├── ftplugin/sql.lua        # per-SQL-buffer setup: highlights, initial winbar
├── lua/abcql/
│   ├── init.lua            # setup(), version
│   ├── version.lua         # the single version string
│   ├── config.lua          # config proxy (ui / query / backend sections)
│   ├── config/             # loader (file merging), editor (add/update prompts)
│   ├── backend/            # spawning abcql-backend: call / call_sync / session
│   ├── db/                 # datasources, adapters, query orchestration, analysis, sessions
│   ├── ui/                 # layout, results renderer, view (sort/filter), tree, status, sticky header
│   ├── lsp/                # language-server client glue
│   ├── history/            # history API and on-disk storage
│   ├── export/             # export flow and format registry
│   ├── secret/             # keyring wrapper
│   ├── fs.lua              # private atomic file writes
│   └── health.lua          # :checkhealth abcql
├── backend/                # Go module: abcql-backend
│   ├── main.go             # subcommand dispatch, command registry
│   ├── protocol.go         # Request / Response types
│   ├── exec.go             # engine-independent execution, batches
│   ├── mysql.go sqlite.go  # engine openers, column kinds
│   ├── session*.go         # serve
│   ├── schema.go analyze.go export.go secret.go lsp.go proxy.go
│   ├── internal/           # sqltext, sqlcontext, dialect, lsp, export, keyring
│   └── tools/exampledb/    # generator for the example databases
├── tests/                  # Lua specs (plenary), mirroring lua/abcql/
├── examples/               # sample .abcql.lua, SQL files and showcase.db (SQLite)
├── docker/ compose.yml     # test MySQL server for the shop database
└── docs/                   # this documentation (VitePress)
```

## Where to go next

- [Go backend](./backend): subcommands and internal packages
- [Lua plugin](./lua-plugin): the module map and how the pieces call each other
- [Query lifecycle](/processes/query-lifecycle): what happens when you press `<leader>Se`
