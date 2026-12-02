// Package internal is the root of the packages that hold abcql-backend's
// engine-independent logic, moved out of the Lua plugin milestone by milestone
// (see docs/specs/REFACTORING.md).
//
// Each concern gets its own package with its own tests, for example:
//
//	internal/sqltext   SQL text analysis: splitting, classification, lint, auto-LIMIT (M1)
//	internal/dialect   per-engine introspection SQL, escaping, qualified names (M2)
//	internal/sqlcontext  the completion context at a cursor: clause, aliases, joins (M3)
//	internal/lsp       the SQL language server: protocol, schema cache, features (M3)
//	internal/export    result export formats: csv, tsv, json, markdown, values, rows, insert, update (M4)
//	internal/keyring   the freedesktop Secret Service client: lookup and store over D-Bus (M5)
//
// Packages here never read stdin or write stdout. package main parses the
// command line, decodes the JSON request, calls into these packages and
// encodes the JSON response; a one-shot command is registered in the
// commands map in main.go.
package internal
