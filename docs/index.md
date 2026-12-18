---
layout: home

hero:
  name: abcql.nvim
  text: A Better Client for Query Languages
  tagline: A DataGrip / DBeaver-style database client that lives inside Neovim.
  actions:
    - theme: brand
      text: User guide
      link: /guide/
    - theme: alt
      text: Architecture
      link: /architecture/
    - theme: alt
      text: Reference
      link: /reference/configuration

features:
  - title: Run SQL where you write it
    details: Run the statement under the cursor, a selection or a whole file against MySQL or SQLite. Results show in a sortable, filterable panel below the editor.
    link: /guide/running-queries
  - title: Safe by default
    details: Writes ask for confirmation, readonly datasources refuse them, and UPDATE/DELETE without WHERE or TRUNCATE are flagged while you type and always confirmed.
    link: /guide/running-queries#dangerous-statements
  - title: Schema-aware editing
    details: A real language server (abcql-backend lsp) gives completion, join suggestions, hover, diagnostics and code actions from the live schema.
    link: /guide/language-features
  - title: One small Go binary
    details: abcql-backend talks to the database through native drivers. No mysql or sqlite3 CLI, no daemon, and it works on its own, without Neovim.
    link: /architecture/backend
  - title: Credentials kept out of files
    details: Passwords can live in the Linux keyring (Secret Service). They reach the backend over stdin only, never argv, the environment or LSP messages.
    link: /architecture/security
  - title: History, export, sessions
    details: Every run is kept in history. Results export to CSV, TSV, JSON, Markdown, INSERT or UPDATE. Opt-in persistent sessions keep transactions open across runs.
    link: /guide/history
---

<div style="margin-top: 3rem">

![abcql.nvim overview](../abcql-overview.png)

</div>

## Who these docs are for

- **Users**: start at the [User guide](/guide/), then use the [Reference](/reference/configuration)
  to look up options, commands and keys.
- **Developers**: start at the [Architecture overview](/architecture/), then read the
  [Processes](/processes/query-lifecycle) pages for how a feature runs end to end, and
  [Development](/development/) to build, test and release.
- **Keeping track**: [Feature status](/reference/feature-status) lists what is implemented,
  what is partial and what is planned.
