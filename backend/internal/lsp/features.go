package lsp

import (
	"fmt"
	"regexp"
	"sort"
	"strings"
	"unicode/utf8"

	"github.com/cristianradulescu/abcql-backend/internal/dialect"
	"github.com/cristianradulescu/abcql-backend/internal/sqlcontext"
	"github.com/cristianradulescu/abcql-backend/internal/sqltext"
)

// LSP SymbolKind values used here.
const (
	symbolClass    = 5
	symbolField    = 8
	symbolFunction = 12
)

// resolved is the table or column an identifier stands for.
type resolved struct {
	database, table string
	column          *dialect.Column // nil for a table
	ident           *sqlcontext.Identifier
}

func columnIn(cache *Cache, db, table, name string) *dialect.Column {
	want := sqlcontext.Lower(name)
	for _, c := range cache.Columns(db, table) {
		if sqlcontext.Lower(c.Name) == want {
			return &c
		}
	}
	return nil
}

// resolveAt resolves the identifier under a 0-based line and byte column.
func resolveAt(cache *Cache, doc *document, row, col int) *resolved {
	ident := sqlcontext.IdentifierAt(doc.line(row), col)
	if ident == nil {
		return nil
	}
	ctx := doc.statementAt(row, col)

	if ident.Qualifier != "" {
		// alias.column / table.column / database.table
		table, database, ok := sqlcontext.ResolveAlias(ident.Qualifier, ctx.text)
		if !ok {
			table = ident.Qualifier
		}
		if db, real, ok := cache.FindTable(table, database); ok {
			if c := columnIn(cache, db, real, ident.Name); c != nil {
				return &resolved{database: db, table: real, column: c, ident: ident}
			}
		}
		if db, real, ok := cache.FindTable(ident.Name, ident.Qualifier); ok {
			return &resolved{database: db, table: real, ident: ident}
		}
		return nil
	}

	if db, real, ok := cache.FindTable(ident.Name, ""); ok {
		return &resolved{database: db, table: real, ident: ident}
	}
	for _, t := range knownTables(cache, ctx.text) {
		if c := columnIn(cache, t.database, t.name, ident.Name); c != nil {
			return &resolved{database: t.database, table: t.name, column: c, ident: ident}
		}
	}
	return nil
}

// tableMarkdown describes a table: its columns, types and keys.
func tableMarkdown(cache *Cache, database, table string) string {
	columns := cache.Columns(database, table)
	pk := map[string]bool{}
	fks := map[string]dialect.ForeignKey{}
	if cons := cache.Constraints(database, table); cons != nil {
		for _, c := range cons.PrimaryKey {
			pk[c] = true
		}
		for _, fk := range cons.ForeignKeys {
			fks[fk.Column] = fk
		}
	}
	lines := []string{
		fmt.Sprintf("**%s.%s** (table, %d columns)", database, table, len(columns)),
		"",
		"| column | type | |",
		"|---|---|---|",
	}
	for _, c := range columns {
		var marks []string
		if pk[c.Name] {
			marks = append(marks, "PK")
		}
		if fk, ok := fks[c.Name]; ok {
			marks = append(marks, "FK → "+fk.RefTable+"."+fk.RefColumn)
		}
		lines = append(lines, fmt.Sprintf("| `%s` | %s | %s |", c.Name, c.Type, strings.Join(marks, ", ")))
	}
	return strings.Join(lines, "\n")
}

// columnMarkdown describes a column: its type, table and key membership.
func columnMarkdown(cache *Cache, database, table string, column dialect.Column) string {
	lines := []string{fmt.Sprintf("**%s.%s** `%s`", table, column.Name, column.Type)}
	if cons := cache.Constraints(database, table); cons != nil {
		for _, c := range cons.PrimaryKey {
			if c == column.Name {
				lines = append(lines, "", "Primary key")
			}
		}
		for _, fk := range cons.ForeignKeys {
			if fk.Column == column.Name {
				lines = append(lines, "", fmt.Sprintf("Foreign key → %s.%s", fk.RefTable, fk.RefColumn))
			}
		}
	}
	lines = append(lines, "", fmt.Sprintf("Table: %s.%s", database, table))
	return strings.Join(lines, "\n")
}

func (s *Server) hover(p textDocumentPositionParams) any {
	v := s.view(p.TextDocument.URI)
	if v.doc == nil || v.cache == nil {
		return nil
	}
	row := p.Position.Line
	line := v.doc.line(row)
	r := resolveAt(v.cache, v.doc, row, v.enc.toByte(line, p.Position.Character))
	if r == nil {
		return nil
	}
	value := ""
	if r.column == nil {
		value = tableMarkdown(v.cache, r.database, r.table)
	} else {
		value = columnMarkdown(v.cache, r.database, r.table, *r.column)
	}
	return map[string]any{
		"contents": map[string]string{"kind": "markdown", "value": value},
		"range": Range{
			Start: Position{Line: row, Character: v.enc.fromByte(line, r.ident.StartCol)},
			End:   Position{Line: row, Character: v.enc.fromByte(line, r.ident.EndCol)},
		},
	}
}

var spaceRunRe = regexp.MustCompile(`[ \t\n\v\f\r]+`)

// statementLabel names a statement: its first keyword and tables, or its
// first words.
func statementLabel(stmt *sqltext.Statement) string {
	keyword := sqltext.FirstKeyword(stmt.Text)
	if keyword == "" {
		keyword = "SQL"
	}
	if tables := sqltext.TableNames(stmt.Text); len(tables) > 0 {
		return keyword + " " + strings.Join(tables, ", ")
	}
	flat := spaceRunRe.ReplaceAllString(sqltext.StripLeadingComments(stmt.Text), " ")
	if len(flat) > 40 {
		cut := 37
		for cut > 0 && !utf8.RuneStart(flat[cut]) {
			cut--
		}
		flat = flat[:cut] + "..."
	}
	return flat
}

// documentSymbol is an LSP DocumentSymbol.
type documentSymbol struct {
	Name           string `json:"name"`
	Detail         string `json:"detail"`
	Kind           int    `json:"kind"`
	Range          Range  `json:"range"`
	SelectionRange Range  `json:"selectionRange"`
}

// documentSymbols lists one symbol per statement.
func (s *Server) documentSymbols(uri string) []documentSymbol {
	v := s.view(uri)
	symbols := []documentSymbol{}
	if v.doc == nil {
		return symbols
	}
	for i := range v.doc.stmts {
		st := &v.doc.stmts[i]
		end := v.doc.line(st.EndLine - 1)
		r := Range{
			Start: Position{Line: st.StartLine - 1},
			End:   Position{Line: st.EndLine - 1, Character: v.enc.fromByte(end, len(end))},
		}
		symbols = append(symbols, documentSymbol{
			Name:           statementLabel(st),
			Detail:         fmt.Sprintf("lines %d-%d", st.StartLine, st.EndLine),
			Kind:           symbolFunction,
			Range:          r,
			SelectionRange: r,
		})
	}
	return symbols
}

// workspaceSymbol is an LSP SymbolInformation.
type workspaceSymbol struct {
	Name          string `json:"name"`
	Kind          int    `json:"kind"`
	ContainerName string `json:"containerName"`
	Location      struct {
		URI   string `json:"uri"`
		Range Range  `json:"range"`
	} `json:"location"`
}

// workspaceSymbols lists the tables (and, with a query, the columns) of the
// datasource matching the query. Their location is the start of the last
// document used, so this is a lookup tool rather than a jump.
func (s *Server) workspaceSymbols(query string) []workspaceSymbol {
	s.mu.Lock()
	uri := s.lastURI
	s.mu.Unlock()
	v := s.view(uri)
	symbols := []workspaceSymbol{}
	if v.cache == nil || uri == "" {
		return symbols
	}
	query = sqlcontext.Lower(query)
	add := func(name string, kind int, container string) {
		sym := workspaceSymbol{Name: name, Kind: kind, ContainerName: container}
		sym.Location.URI = uri
		symbols = append(symbols, sym)
	}
	for _, db := range v.cache.Databases() {
		for _, t := range v.cache.Tables(db) {
			if query == "" || strings.Contains(sqlcontext.Lower(t), query) {
				add(t, symbolClass, db)
			}
			if query == "" {
				continue
			}
			for _, c := range v.cache.Columns(db, t) {
				if strings.Contains(sqlcontext.Lower(c.Name), query) {
					add(c.Name, symbolField, db+"."+t)
				}
			}
		}
	}
	sort.SliceStable(symbols, func(i, j int) bool {
		if symbols[i].Kind != symbols[j].Kind {
			return symbols[i].Kind < symbols[j].Kind
		}
		return symbols[i].Name < symbols[j].Name
	})
	return symbols
}

type codeActionParams struct {
	TextDocument textDocumentIdentifier `json:"textDocument"`
	Range        Range                  `json:"range"`
}

type command struct {
	Title     string `json:"title"`
	Command   string `json:"command"`
	Arguments []any  `json:"arguments"`
}

type textEdit struct {
	Range   Range  `json:"range"`
	NewText string `json:"newText"`
}

type workspaceEdit struct {
	Changes map[string][]textEdit `json:"changes"`
}

type codeAction struct {
	Title   string         `json:"title"`
	Kind    string         `json:"kind"`
	Command *command       `json:"command,omitempty"`
	Edit    *workspaceEdit `json:"edit,omitempty"`
}

var selectStarRe = regexp.MustCompile(`(?i)select[ \t\n\v\f\r]+\*`)

// selectStar is the byte offset of the `*` of the first `SELECT *` in a
// statement's text, or -1.
func selectStar(text string) int {
	for _, m := range selectStarRe.FindAllStringIndex(text, -1) {
		if m[0] == 0 || !isWordByte(text[m[0]-1]) {
			return m[1] - 1
		}
	}
	return -1
}

func isWordByte(c byte) bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_'
}

// codeActions for the statement under the start of the range: run it,
// browse the table under the cursor, insert an INSERT template for it, and
// expand `SELECT *` to the column list.
func (s *Server) codeActions(p codeActionParams) []codeAction {
	uri := p.TextDocument.URI
	v := s.view(uri)
	actions := []codeAction{}
	if v.doc == nil {
		return actions
	}
	row := p.Range.Start.Line
	col := v.enc.toByte(v.doc.line(row), p.Range.Start.Character)
	ctx := v.doc.statementAt(row, col)

	if ctx.stmt != nil {
		actions = append(actions, codeAction{
			Title: "abcql: run this statement",
			Kind:  "source",
			Command: &command{Title: "Run statement", Command: "abcql.run",
				Arguments: []any{map[string]any{"uri": uri, "line": ctx.startLine}}},
		})
	}
	if v.cache == nil {
		return actions
	}

	if r := resolveAt(v.cache, v.doc, row, col); r != nil && v.dia != nil {
		actions = append(actions, codeAction{
			Title: "abcql: browse " + r.table,
			Kind:  "source",
			Command: &command{Title: "Browse table", Command: "abcql.browse", Arguments: []any{map[string]any{
				"sql": fmt.Sprintf("SELECT * FROM %s LIMIT %d", dialect.QualifiedTable(v.dia, r.database, r.table), 1000),
				"uri": uri,
			}}},
		})

		if columns := v.cache.Columns(r.database, r.table); len(columns) > 0 && ctx.stmt != nil {
			names := make([]string, len(columns))
			marks := make([]string, len(columns))
			for i, c := range columns {
				names[i], marks[i] = c.Name, "?"
			}
			template := fmt.Sprintf("\nINSERT INTO %s (%s)\nVALUES (%s);", r.table, strings.Join(names, ", "), strings.Join(marks, ", "))
			// Insert right after the last line of the current statement
			end := v.doc.line(ctx.endLine - 1)
			at := Position{Line: ctx.endLine - 1, Character: v.enc.fromByte(end, len(end))}
			actions = append(actions, codeAction{
				Title: "abcql: insert INSERT template for " + r.table,
				Kind:  "refactor",
				Edit:  &workspaceEdit{Changes: map[string][]textEdit{uri: {{Range: Range{Start: at, End: at}, NewText: template}}}},
			})
		}
	}

	if ctx.stmt != nil {
		star := selectStar(ctx.stmt.Text)
		tables := knownTables(v.cache, ctx.text)
		if star >= 0 && len(tables) > 0 {
			var names []string
			qualify := len(tables) > 1
			for _, t := range tables {
				for _, c := range v.cache.Columns(t.database, t.name) {
					if qualify {
						names = append(names, t.name+"."+c.Name)
					} else {
						names = append(names, c.Name)
					}
				}
			}
			if len(names) > 0 {
				line, bcol := textPosition(ctx.stmt, star)
				text := v.doc.line(line)
				r := Range{
					Start: Position{Line: line, Character: v.enc.fromByte(text, bcol)},
					End:   Position{Line: line, Character: v.enc.fromByte(text, bcol+1)},
				}
				actions = append(actions, codeAction{
					Title: "abcql: expand * to the column list",
					Kind:  "refactor.rewrite",
					Edit:  &workspaceEdit{Changes: map[string][]textEdit{uri: {{Range: r, NewText: strings.Join(names, ", ")}}}},
				})
			}
		}
	}
	return actions
}
