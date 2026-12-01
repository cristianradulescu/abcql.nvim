package lsp

import (
	"fmt"
	"regexp"
	"strings"

	"github.com/cristianradulescu/abcql-backend/internal/dialect"
	"github.com/cristianradulescu/abcql-backend/internal/sqlcontext"
	"github.com/cristianradulescu/abcql-backend/internal/sqltext"
)

// LSP CompletionItemKind values used here.
const (
	kindField   = 5
	kindClass   = 7
	kindModule  = 9
	kindKeyword = 14
	kindSnippet = 15
	snippetFmt  = 2 // InsertTextFormat.Snippet
)

// Sort groups: lower sorts first. Join suggestions come first, then items
// from the statement's own tables, the schema-wide fallback, keywords last.
const (
	rankJoin = iota
	rankPrimary
	rankSecondary
	rankKeyword
)

// sqlKeywords are always offered, ranked last.
var sqlKeywords = []string{
	"SELECT", "FROM", "WHERE", "JOIN", "LEFT JOIN", "RIGHT JOIN", "INNER JOIN", "OUTER JOIN", "ON", "AND",
	"OR", "NOT", "IN", "EXISTS", "BETWEEN", "LIKE", "IS", "NULL", "ORDER BY", "GROUP BY", "HAVING", "LIMIT",
	"OFFSET", "INSERT", "INTO", "VALUES", "UPDATE", "SET", "DELETE", "CREATE", "ALTER", "DROP", "TABLE",
	"DATABASE", "INDEX", "VIEW", "AS", "DISTINCT", "COUNT", "SUM", "AVG", "MAX", "MIN", "CASE", "WHEN",
	"THEN", "ELSE", "END", "UNION", "ALL", "ASC", "DESC", "USE", "SHOW", "SHOW CREATE TABLE", "DESCRIBE",
}

type labelDetails struct {
	Description string `json:"description,omitempty"`
}

// CompletionItem is an LSP completion item.
type CompletionItem struct {
	Label            string        `json:"label"`
	LabelDetails     *labelDetails `json:"labelDetails,omitempty"`
	Kind             int           `json:"kind"`
	Detail           string        `json:"detail,omitempty"`
	Documentation    string        `json:"documentation,omitempty"`
	InsertText       string        `json:"insertText,omitempty"`
	InsertTextFormat int           `json:"insertTextFormat,omitempty"`
	SortText         string        `json:"sortText"`
	FilterText       string        `json:"filterText"`
}

// matchPriority is 0 for a prefix match (or no partial), 1 for a substring
// match; ok is false when name doesn't match.
func matchPriority(name, partialLower string) (int, bool) {
	l := sqlcontext.Lower(name)
	if partialLower == "" || strings.HasPrefix(l, partialLower) {
		return 0, true
	}
	if strings.Contains(l, partialLower) {
		return 1, true
	}
	return 0, false
}

type itemOpts struct {
	label, detail, documentation, description, partial string
	kind, rank                                         int
}

func makeItem(o itemOpts) (CompletionItem, bool) {
	p, ok := matchPriority(o.label, sqlcontext.Lower(o.partial))
	if !ok {
		return CompletionItem{}, false
	}
	item := CompletionItem{
		Label:         o.label,
		Kind:          o.kind,
		Detail:        o.detail,
		Documentation: o.documentation,
		InsertText:    o.label,
		SortText:      fmt.Sprintf("%d%d_%s", o.rank, p, sqlcontext.Lower(o.label)),
		FilterText:    o.label,
	}
	if o.description != "" {
		item.LabelDetails = &labelDetails{Description: o.description}
	}
	return item, true
}

// completionList collects items.
type completionList []CompletionItem

func (l *completionList) add(item CompletionItem, ok bool) {
	if ok {
		*l = append(*l, item)
	}
}

func (l *completionList) databases(databases []string, partial string) {
	for _, db := range databases {
		l.add(makeItem(itemOpts{label: db, kind: kindModule, detail: "Database", documentation: "Database: " + db,
			partial: partial, rank: rankPrimary}))
	}
}

func (l *completionList) tables(tables []string, partial, database string) {
	for _, t := range tables {
		o := itemOpts{label: t, kind: kindClass, detail: "Table", documentation: "Type: TABLE", partial: partial, rank: rankPrimary}
		if database != "" {
			o.detail = "Table in database: " + database
			o.description = database
		}
		l.add(makeItem(o))
	}
}

func (l *completionList) columns(columns []dialect.Column, partial, table, alias string, rank int) {
	for _, c := range columns {
		o := itemOpts{label: c.Name, kind: kindField, detail: c.Type, documentation: "Type: " + c.Type, partial: partial,
			rank: rank, description: table}
		if alias != "" && table != "" && alias != table {
			o.detail = fmt.Sprintf("%s (%s → %s)", c.Type, alias, table)
			o.documentation = fmt.Sprintf("Type: %s\nTable: %s (alias: %s)", c.Type, table, alias)
		} else if table != "" {
			o.detail = fmt.Sprintf("%s (%s)", c.Type, table)
			o.documentation = fmt.Sprintf("Type: %s\nTable: %s", c.Type, table)
		}
		l.add(makeItem(o))
	}
}

func (l *completionList) keywords(partial string) {
	for _, kw := range sqlKeywords {
		l.add(makeItem(itemOpts{label: kw, kind: kindKeyword, detail: "SQL Keyword", documentation: "SQL keyword: " + kw,
			partial: partial, rank: rankKeyword}))
	}
}

// insertSnippets expand `INSERT INTO <table>` into a full statement with the
// table's columns as tab stops.
func (l *completionList) insertSnippets(cache *Cache, partial string) {
	partialLower := sqlcontext.Lower(partial)
	for _, db := range cache.Databases() {
		for _, table := range cache.Tables(db) {
			columns := cache.Columns(db, table)
			if _, ok := matchPriority(table, partialLower); !ok || len(columns) == 0 {
				continue
			}
			names := make([]string, len(columns))
			stops := make([]string, len(columns))
			for i, c := range columns {
				names[i] = c.Name
				stops[i] = fmt.Sprintf("${%d:%s}", i+1, c.Name)
			}
			*l = append(*l, CompletionItem{
				Label:            table + " (…) VALUES (…)",
				Kind:             kindSnippet,
				Detail:           "INSERT template for " + table,
				Documentation:    "Columns: " + strings.Join(names, ", "),
				InsertText:       fmt.Sprintf("%s (%s)\nVALUES (%s)", table, strings.Join(names, ", "), strings.Join(stops, ", ")),
				InsertTextFormat: snippetFmt,
				SortText:         fmt.Sprintf("%d1_%s", rankPrimary, sqlcontext.Lower(table)),
				FilterText:       table,
			})
		}
	}
}

var conditionFilterRe = regexp.MustCompile(`[=.]`)

// joinConditionItems offer `a.col = b.col [AND ...]` snippets.
func (l *completionList) joinConditionItems(conds []joinCondition, partial string) {
	partialLower := sqlcontext.Lower(partial)
	for i, c := range conds {
		// Match on any identifier taking part in the condition, not only its start
		if partialLower != "" && !strings.Contains(sqlcontext.Lower(c.text), partialLower) {
			continue
		}
		via, doc := 1, "Suggested from matching column names"
		if c.viaFK {
			via, doc = 0, "Suggested from a foreign key"
		}
		*l = append(*l, CompletionItem{
			Label:         c.text,
			Kind:          kindSnippet,
			Detail:        c.detail,
			Documentation: doc,
			InsertText:    c.text,
			SortText:      fmt.Sprintf("%d%d_%02d", rankJoin, via, i+1),
			FilterText:    conditionFilterRe.ReplaceAllString(c.text, " "),
		})
	}
}

// replaceAlias replaces `alias.` at identifier starts in condition with
// `$1.`, so renaming the snippet's alias updates the condition too.
func replaceAlias(condition, alias string) string {
	prefix := alias + "."
	var b strings.Builder
	for i := 0; i < len(condition); {
		if strings.HasPrefix(condition[i:], prefix) && (i == 0 || !isIdentByte(condition[i-1])) {
			b.WriteString("$1.")
			i += len(prefix)
			continue
		}
		b.WriteByte(condition[i])
		i++
	}
	return b.String()
}

func isIdentByte(c byte) bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '$'
}

// joinTableItems offer `JOIN table alias ON condition` snippets.
func (l *completionList) joinTableItems(joins []joinSuggestion, partial string) {
	partialLower := sqlcontext.Lower(partial)
	for i, j := range joins {
		if _, ok := matchPriority(j.table, partialLower); !ok {
			continue
		}
		*l = append(*l, CompletionItem{
			Label:            fmt.Sprintf("%s %s ON %s", j.table, j.alias, j.condition),
			Kind:             kindSnippet,
			Detail:           j.detail,
			Documentation:    "Join suggested from a foreign key",
			InsertText:       fmt.Sprintf("%s ${1:%s} ON %s", j.table, j.alias, replaceAlias(j.condition, j.alias)),
			InsertTextFormat: snippetFmt,
			SortText:         fmt.Sprintf("%d0_%02d", rankJoin, i+1),
			FilterText:       j.table,
		})
	}
}

// columnsFromTables offers the columns of the named tables, each column name
// once.
func (l *completionList) columnsFromTables(cache *Cache, tables []string, partial string, rank int) {
	seen := map[string]bool{}
	for _, name := range tables {
		db, real, ok := cache.FindTable(name, "")
		if !ok {
			continue
		}
		for _, c := range cache.Columns(db, real) {
			if !seen[c.Name] {
				seen[c.Name] = true
				l.columns([]dialect.Column{c}, partial, real, "", rank)
			}
		}
	}
}

func (s *Server) completion(p textDocumentPositionParams) []CompletionItem {
	v := s.view(p.TextDocument.URI)
	items := completionList{}
	if v.doc == nil {
		return items
	}
	row := p.Position.Line
	col := v.enc.toByte(v.doc.line(row), p.Position.Character)
	ctx := v.doc.statementAt(row, col)
	c := sqlcontext.ParseContext(ctx.before, len(ctx.before)+1, ctx.text)

	if cache := v.cache; cache != nil {
		switch c.Type {
		case sqlcontext.Database:
			items.databases(cache.Databases(), c.Partial)
		case sqlcontext.Table:
			if c.Database != "" {
				items.tables(cache.TablesIn(c.Database), c.Partial, c.Database)
				break
			}
			for _, db := range cache.Databases() {
				items.tables(cache.Tables(db), c.Partial, db)
			}
			if c.Clause == "INSERT INTO" || c.Clause == "INTO" {
				items.insertSnippets(cache, c.Partial)
			} else if strings.Contains(c.Clause, "JOIN") {
				items.joinTableItems(joinTableSuggestions(cache, ctx.text), c.Partial)
			}
		case sqlcontext.Column:
			if c.Table != "" {
				if db, real, ok := cache.FindTable(c.Table, c.Database); ok {
					items.columns(cache.Columns(db, real), c.Partial, real, c.ResolvedFromAlias, rankPrimary)
				}
				break
			}
			if c.Clause == "ON" {
				items.joinConditionItems(joinConditionsAt(cache, ctx.text, ctx.before), c.Partial)
			}
			fromStatement := completionList{}
			fromStatement.columnsFromTables(cache, sqltext.TableNames(ctx.text), c.Partial, rankPrimary)
			if len(fromStatement) > 0 {
				items = append(items, fromStatement...)
				break
			}
			// No resolvable tables in the statement: offer every column, ranked lower
			for _, db := range cache.Databases() {
				for _, t := range cache.Tables(db) {
					items.columns(cache.Columns(db, t), c.Partial, t, "", rankSecondary)
				}
			}
		}
	}

	// Keywords are always available, ranked after schema items
	items.keywords(c.Partial)
	return items
}
