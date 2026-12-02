// Package internal is the root of the packages that hold abcql-backend's
// engine-independent logic.
//
// Each concern gets its own package with its own tests, for example:
//
//	internal/sqltext   SQL text analysis: splitting, classification, lint, auto-LIMIT
//	internal/dialect   per-engine introspection SQL, escaping, qualified names
//	internal/sqlcontext  the completion context at a cursor: clause, aliases, joins
//	internal/lsp       the SQL language server: protocol, schema cache, features
//	internal/export    result export formats: csv, tsv, json, markdown, values, rows, insert, update
//	internal/keyring   the freedesktop Secret Service client: lookup and store over D-Bus
//
// Packages here never read stdin or write stdout. package main parses the
// command line, decodes the JSON request, calls into these packages and
// encodes the JSON response; a one-shot command is registered in the
// commands map in main.go.
package internal
