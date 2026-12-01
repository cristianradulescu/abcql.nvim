package lsp

import (
	"encoding/json"
	"sort"
	"strings"
	"testing"

	"github.com/cristianradulescu/abcql-backend/internal/dialect"
)

// The cases of the former tests/abcql/lsp/server_spec.lua.

func fk(column, refTable, refColumn, constraint string) dialect.ForeignKey {
	return dialect.ForeignKey{Column: column, RefTable: refTable, RefColumn: refColumn, Constraint: constraint}
}

func cols(pairs ...string) []dialect.Column {
	out := []dialect.Column{}
	for i := 0; i < len(pairs); i += 2 {
		out = append(out, dialect.Column{Name: pairs[i], Type: pairs[i+1]})
	}
	return out
}

func shopSnapshot() *dialect.Snapshot {
	return &dialect.Snapshot{
		Databases: []string{"shop"},
		Tables:    map[string][]string{"shop": {"Employees", "departments", "dept_emp", "audit"}},
		Columns: map[string][]dialect.Column{
			"shop.Employees":   cols("emp_no", "int", "first_name", "varchar(14)"),
			"shop.departments": cols("dept_no", "char(4)", "dept_name", "varchar(40)"),
			"shop.dept_emp":    cols("emp_no", "int", "dept_no", "char(4)"),
			"shop.audit":       cols("emp_no", "int", "dept_no", "char(4)", "first_name", "varchar(14)"),
		},
		Constraints: map[string]*dialect.Constraints{
			"shop.Employees": {PrimaryKey: []string{"emp_no"}, ForeignKeys: []dialect.ForeignKey{}},
			"shop.dept_emp": {PrimaryKey: []string{"emp_no", "dept_no"}, ForeignKeys: []dialect.ForeignKey{
				fk("dept_no", "departments", "dept_no", "fk_dept"),
				fk("emp_no", "Employees", "emp_no", "fk_emp"),
			}},
			"shop.audit": {PrimaryKey: []string{}, ForeignKeys: []dialect.ForeignKey{
				fk("emp_no", "dept_emp", "emp_no", "fk_pair"),
				fk("dept_no", "dept_emp", "dept_no", "fk_pair"),
			}},
		},
	}
}

const testURI = "file:///tmp/test.sql"

// testServer is a server with the shop schema loaded, without a client.
func testServer(t *testing.T, lines ...string) *Server {
	t.Helper()
	s := New(Options{})
	s.out = &writer{out: &strings.Builder{}}
	s.enc = utf8Encoding
	s.initialized = true
	s.init = initOptions{Datasource: "dev", Database: "shop"}
	s.conn = &Connection{Dialect: dialect.MySQL{}}
	s.cache = NewCache(shopSnapshot())
	s.docs[testURI] = newDocument(testURI, strings.Join(lines, "\n"))
	t.Cleanup(s.stop)
	return s
}

func (s *Server) setLines(lines ...string) {
	s.docs[testURI] = newDocument(testURI, strings.Join(lines, "\n"))
}

func complete(s *Server, line, char int) []CompletionItem {
	return s.completion(textDocumentPositionParams{
		TextDocument: textDocumentIdentifier{URI: testURI},
		Position:     Position{Line: line, Character: char},
	})
}

func find(items []CompletionItem, label string) *CompletionItem {
	for i := range items {
		if items[i].Label == label {
			return &items[i]
		}
	}
	return nil
}

func fieldLabels(items []CompletionItem) []string {
	var out []string
	for _, it := range items {
		if it.Kind == kindField {
			out = append(out, it.Label)
		}
	}
	sort.Strings(out)
	return out
}

func TestCompletion(t *testing.T) {
	t.Run("multi-line SELECT list", func(t *testing.T) {
		s := testServer(t, "SELECT", "  emp_no,", "  fi", "FROM Employees;")
		items := complete(s, 2, 4)
		if find(items, "first_name") == nil || find(items, "dept_name") != nil {
			t.Errorf("want first_name only from Employees, got %v", fieldLabels(items))
		}
	})
	t.Run("alias declared after the cursor", func(t *testing.T) {
		s := testServer(t, "SELECT e.", "FROM Employees e;")
		if got := strings.Join(fieldLabels(complete(s, 0, 9)), ","); got != "emp_no,first_name" {
			t.Errorf("got %s", got)
		}
	})
	t.Run("aliases scoped to the statement", func(t *testing.T) {
		s := testServer(t, "SELECT * FROM departments d;", "", "SELECT d.", "FROM dept_emp d;")
		if got := strings.Join(fieldLabels(complete(s, 2, 9)), ","); got != "dept_no,emp_no" {
			t.Errorf("got %s", got)
		}
	})
	t.Run("case-insensitive table names", func(t *testing.T) {
		s := testServer(t, "SELECT  FROM employees;")
		if find(complete(s, 0, 7), "first_name") == nil {
			t.Error("first_name missing")
		}
	})
	t.Run("tables after a comma in FROM", func(t *testing.T) {
		s := testServer(t, "SELECT * FROM Employees, dep")
		items := complete(s, 0, 28)
		if find(items, "departments") == nil || find(items, "dept_name") != nil {
			t.Error("want tables, not columns")
		}
	})
	t.Run("keywords always, ranked after schema items", func(t *testing.T) {
		s := testServer(t, "SELECT * FROM Employees WHERE emp_no = 1 AN")
		if find(complete(s, 0, 43), "AND") == nil {
			t.Error("AND missing")
		}
		s.setLines("SELECT e FROM Employees")
		items := complete(s, 0, 8)
		col, kw := find(items, "emp_no"), find(items, "EXISTS")
		if col == nil || kw == nil || col.SortText >= kw.SortText {
			t.Errorf("column should sort before keyword: %+v %+v", col, kw)
		}
	})
	t.Run("all columns ranked lower without a known table", func(t *testing.T) {
		s := testServer(t, "SELECT dept_")
		col := find(complete(s, 0, 12), "dept_name")
		if col == nil || col.SortText[0] != '0'+rankSecondary {
			t.Errorf("got %+v", col)
		}
	})
	t.Run("tables of a qualified database", func(t *testing.T) {
		s := testServer(t, "SELECT * FROM SHOP.dep")
		if find(complete(s, 0, 22), "departments") == nil {
			t.Error("departments missing")
		}
	})
	t.Run("INSERT snippets", func(t *testing.T) {
		s := testServer(t, "INSERT INTO dep")
		snippet := find(complete(s, 0, 15), "departments (…) VALUES (…)")
		if snippet == nil || snippet.InsertTextFormat != 2 || !strings.Contains(snippet.InsertText, "${1:dept_no}") {
			t.Errorf("got %+v", snippet)
		}
	})
	t.Run("keywords only without a schema", func(t *testing.T) {
		s := testServer(t, "SELECT ")
		s.cache = nil
		items := complete(s, 0, 7)
		for _, it := range items {
			if it.Kind != kindKeyword {
				t.Fatalf("unexpected %+v", it)
			}
		}
		if len(items) == 0 {
			t.Error("no keywords")
		}
	})
	t.Run("statement starting mid-line", func(t *testing.T) {
		s := testServer(t, "SELECT * FROM Employees; ")
		items := complete(s, 0, 25)
		if find(items, "departments") != nil {
			t.Error("want keyword context, not the previous statement's FROM")
		}
		s.setLines("SELECT 1; SELECT * FROM ")
		if find(complete(s, 0, 24), "departments") == nil {
			t.Error("want the second statement's FROM")
		}
	})
}

func TestJoinSuggestions(t *testing.T) {
	t.Run("FK conditions after ON, with aliases", func(t *testing.T) {
		s := testServer(t, "SELECT * FROM Employees e JOIN dept_emp de ON ")
		items := complete(s, 0, 46)
		cond := find(items, "de.emp_no = e.emp_no")
		if cond == nil || cond.Kind != kindSnippet || cond.Detail != "FK dept_emp → Employees" {
			t.Fatalf("got %+v", cond)
		}
		if cond.SortText >= find(items, "emp_no").SortText {
			t.Error("condition should rank before columns")
		}
	})
	t.Run("table names and both FK directions", func(t *testing.T) {
		s := testServer(t, "SELECT * FROM dept_emp JOIN departments ON ")
		if find(complete(s, 0, 43), "departments.dept_no = dept_emp.dept_no") == nil {
			t.Error("missing")
		}
	})
	t.Run("composite keys and same-name fallbacks", func(t *testing.T) {
		s := testServer(t, "SELECT * FROM dept_emp d JOIN audit a ON ")
		items := complete(s, 0, 41)
		if find(items, "a.emp_no = d.emp_no AND a.dept_no = d.dept_no") == nil || find(items, "a.emp_no = d.emp_no") != nil {
			t.Error("composite key should stay whole")
		}
		s.setLines("SELECT * FROM Employees e JOIN audit a ON ")
		items = complete(s, 0, 42)
		byName, byFK := find(items, "a.first_name = e.first_name"), find(items, "a.emp_no = e.emp_no")
		if byName == nil || byFK == nil || byName.SortText <= byFK.SortText {
			t.Errorf("same-name condition should rank after FK: %+v %+v", byName, byFK)
		}
	})
	t.Run("filter by any identifier", func(t *testing.T) {
		s := testServer(t, "SELECT * FROM Employees e JOIN dept_emp de ON emp")
		if find(complete(s, 0, 49), "de.emp_no = e.emp_no") == nil {
			t.Error("missing")
		}
	})
	t.Run("JOIN snippets", func(t *testing.T) {
		s := testServer(t, "SELECT * FROM Employees e JOIN ")
		items := complete(s, 0, 31)
		snippet := find(items, "dept_emp de ON de.emp_no = e.emp_no")
		if snippet == nil || snippet.InsertText != "dept_emp ${1:de} ON $1.emp_no = e.emp_no" || snippet.InsertTextFormat != 2 {
			t.Fatalf("got %+v", snippet)
		}
		if find(items, "departments d ON d.dept_no = e.dept_no") != nil {
			t.Error("departments has no FK to Employees")
		}
		if snippet.SortText >= find(items, "departments").SortText {
			t.Error("snippet should rank before tables")
		}
	})
	t.Run("unused alias", func(t *testing.T) {
		s := testServer(t, "SELECT * FROM departments d JOIN ")
		if find(complete(s, 0, 33), "dept_emp de ON de.dept_no = d.dept_no") == nil {
			t.Error("de missing")
		}
		s.setLines("SELECT * FROM departments de JOIN ")
		if find(complete(s, 0, 34), "dept_emp de2 ON de2.dept_no = de.dept_no") == nil {
			t.Error("de2 missing")
		}
	})
	t.Run("alias replaced only at identifier starts", func(t *testing.T) {
		if got := replaceAlias("e.emp_no = de.emp_no", "e"); got != "$1.emp_no = de.emp_no" {
			t.Errorf("got %s", got)
		}
	})
}

func hoverValue(t *testing.T, s *Server, line, char int) (string, Range) {
	t.Helper()
	h := s.hover(textDocumentPositionParams{TextDocument: textDocumentIdentifier{URI: testURI}, Position: Position{Line: line, Character: char}})
	if h == nil {
		return "", Range{}
	}
	m := h.(map[string]any)
	return m["contents"].(map[string]string)["value"], m["range"].(Range)
}

func TestHover(t *testing.T) {
	s := testServer(t, "SELECT * FROM dept_emp;")
	value, r := hoverValue(t, s, 0, 16)
	if !strings.Contains(value, "**shop.dept_emp**") || !strings.Contains(value, "FK → departments.dept_no") || r.Start.Character != 14 {
		t.Errorf("table hover: %q %+v", value, r)
	}

	s.setLines("SELECT e.emp_no FROM Employees e;")
	value, _ = hoverValue(t, s, 0, 11)
	if !strings.Contains(value, "**Employees.emp_no** `int`") || !strings.Contains(value, "Primary key") {
		t.Errorf("alias column hover: %q", value)
	}

	s.setLines("SELECT dept_name FROM departments;")
	if value, _ = hoverValue(t, s, 0, 9); !strings.Contains(value, "varchar(40)") {
		t.Errorf("unqualified column hover: %q", value)
	}

	s.setLines("SELECT nothing FROM nowhere;")
	if value, _ = hoverValue(t, s, 0, 9); value != "" {
		t.Errorf("unknown identifier: %q", value)
	}
}

func TestDocumentSymbols(t *testing.T) {
	s := testServer(t, "SELECT * FROM Employees;", "", "UPDATE departments SET dept_name = 'x'", "WHERE dept_no = 'd1';")
	symbols := s.documentSymbols(testURI)
	if len(symbols) != 2 || symbols[0].Name != "SELECT Employees" || symbols[1].Name != "UPDATE departments" ||
		symbols[1].Range.Start.Line != 2 || symbols[1].Range.End.Line != 3 {
		t.Errorf("got %+v", symbols)
	}
}

func TestWorkspaceSymbols(t *testing.T) {
	s := testServer(t, "")
	s.lastURI = testURI
	names := map[string]bool{}
	for _, sym := range s.workspaceSymbols("dep") {
		names[sym.Name] = true
	}
	for _, want := range []string{"departments", "dept_emp", "dept_name", "dept_no"} {
		if !names[want] {
			t.Errorf("%s missing", want)
		}
	}
	if names["first_name"] || names["Employees"] {
		t.Errorf("unexpected: %v", names)
	}
}

func actions(s *Server, line, char int) []codeAction {
	return s.codeActions(codeActionParams{
		TextDocument: textDocumentIdentifier{URI: testURI},
		Range:        Range{Start: Position{Line: line, Character: char}, End: Position{Line: line, Character: char}},
	})
}

func TestCodeActions(t *testing.T) {
	s := testServer(t, "SELECT * FROM departments;")
	byTitle := map[string]codeAction{}
	for _, a := range actions(s, 0, 16) {
		byTitle[a.Title] = a
	}
	run, ok := byTitle["abcql: run this statement"]
	if !ok || run.Command.Command != "abcql.run" {
		t.Errorf("run: %+v", run)
	}
	browse := byTitle["abcql: browse departments"]
	if browse.Command == nil || browse.Command.Command != "abcql.browse" ||
		browse.Command.Arguments[0].(map[string]any)["sql"] != "SELECT * FROM `shop`.`departments` LIMIT 1000" {
		t.Errorf("browse: %+v", browse)
	}
	expand := byTitle["abcql: expand * to the column list"].Edit.Changes[testURI][0]
	if expand.NewText != "dept_no, dept_name" || expand.Range.Start.Character != 7 || expand.Range.End.Character != 8 {
		t.Errorf("expand: %+v", expand)
	}
	insert := byTitle["abcql: insert INSERT template for departments"].Edit.Changes[testURI][0]
	if !strings.Contains(insert.NewText, "INSERT INTO departments (dept_no, dept_name)") || insert.Range.Start.Line != 0 {
		t.Errorf("insert: %+v", insert)
	}

	s.setLines("SELECT * FROM Employees e JOIN dept_emp d ON d.emp_no = e.emp_no;")
	for _, a := range actions(s, 0, 3) {
		if a.Title == "abcql: expand * to the column list" {
			if got := a.Edit.Changes[testURI][0].NewText; got != "Employees.emp_no, Employees.first_name, dept_emp.emp_no, dept_emp.dept_no" {
				t.Errorf("qualified expand: %s", got)
			}
			return
		}
	}
	t.Error("expand action missing")
}

func TestCodeActionExpandsTheStatementsOwnStar(t *testing.T) {
	s := testServer(t, "SELECT 1; SELECT * FROM departments;")
	for _, a := range actions(s, 0, 20) {
		if a.Title == "abcql: expand * to the column list" {
			if c := a.Edit.Changes[testURI][0].Range.Start.Character; c != 17 {
				t.Errorf("star at %d, want 17", c)
			}
			return
		}
	}
	t.Error("expand action missing")
}

func diags(s *Server) []Diagnostic {
	lint := s.init.LintDangerous == nil || *s.init.LintDangerous
	return diagnostics(s.docs[testURI], s.cache, s.enc, lint, s.init.Datasource)
}

func TestDiagnostics(t *testing.T) {
	t.Run("unknown tables with their position", func(t *testing.T) {
		s := testServer(t, "SELECT * FROM Employees;", "SELECT *", "FROM nosuch n JOIN departments d;")
		d := diags(s)
		if len(d) != 1 || d[0].Range.Start != (Position{Line: 2, Character: 5}) || !strings.Contains(d[0].Message, "nosuch") {
			t.Errorf("got %+v", d)
		}
	})
	t.Run("CTE names and CREATE ignored", func(t *testing.T) {
		s := testServer(t, "WITH recent AS (SELECT * FROM Employees) SELECT * FROM recent;", "CREATE TABLE brand_new (id int);")
		if d := diags(s); len(d) != 0 {
			t.Errorf("got %+v", d)
		}
	})
	t.Run("dangerous statements at the keyword", func(t *testing.T) {
		s := testServer(t,
			"SELECT 1; delete from Employees;",
			"UPDATE Employees SET first_name = 'x' WHERE emp_no = 1;",
			"WITH x AS (SELECT 1)",
			"  UPDATE Employees SET first_name = 'y';")
		d := diags(s)
		if len(d) != 2 {
			t.Fatalf("got %+v", d)
		}
		if d[0].Range != (Range{Start: Position{0, 10}, End: Position{0, 16}}) ||
			d[0].Message != "DELETE without WHERE affects every row in Employees" {
			t.Errorf("first: %+v", d[0])
		}
		if d[1].Range.Start != (Position{3, 2}) {
			t.Errorf("second: %+v", d[1])
		}
	})
	t.Run("the dangerous statement, not an earlier match", func(t *testing.T) {
		s := testServer(t, "DELETE FROM Employees WHERE emp_no=1; DELETE FROM Employees;", "/* DELETE FROM x */ DELETE FROM x;")
		s.cache = nil
		d := diags(s)
		if len(d) != 2 || d[0].Range.Start != (Position{0, 38}) || d[1].Range.Start != (Position{1, 20}) {
			t.Errorf("got %+v", d)
		}
	})
	t.Run("without a schema, and lint_dangerous off", func(t *testing.T) {
		s := testServer(t, "TRUNCATE TABLE logs;")
		s.cache = nil
		if d := diags(s); len(d) != 1 {
			t.Errorf("got %+v", d)
		}
		off := false
		s.init.LintDangerous = &off
		if d := diags(s); len(d) != 0 {
			t.Errorf("got %+v", d)
		}
	})
	t.Run("utf-16 columns", func(t *testing.T) {
		s := testServer(t, "SELECT 'é' FROM Employees; DELETE FROM Employees;")
		s.cache = nil
		s.enc = utf16Encoding
		if d := diags(s); len(d) != 1 || d[0].Range.Start.Character != 27 {
			t.Errorf("got %+v", d)
		}
	})
}

func TestEncoding(t *testing.T) {
	line := "a'é😀'b"
	for _, c := range []struct {
		enc        encoding
		byteCol    int
		characters int
	}{{utf8Encoding, 9, 9}, {utf16Encoding, 9, 6}, {utf32Encoding, 9, 5}} {
		if got := c.enc.fromByte(line, c.byteCol); got != c.characters {
			t.Errorf("%s fromByte = %d, want %d", c.enc, got, c.characters)
		}
		if got := c.enc.toByte(line, c.characters); got != c.byteCol {
			t.Errorf("%s toByte = %d, want %d", c.enc, got, c.byteCol)
		}
	}
	if chooseEncoding([]string{"utf-16", "utf-8"}) != utf8Encoding || chooseEncoding(nil) != utf16Encoding {
		t.Error("chooseEncoding")
	}
}

func TestCompletionItemJSON(t *testing.T) {
	s := testServer(t, "SELECT * FROM dep")
	raw, err := json.Marshal(find(complete(s, 0, 17), "departments"))
	if err != nil {
		t.Fatal(err)
	}
	want := `{"label":"departments","labelDetails":{"description":"shop"},"kind":7,"detail":"Table in database: shop","documentation":"Type: TABLE","insertText":"departments","sortText":"10_departments","filterText":"departments"}`
	if string(raw) != want {
		t.Errorf("got %s", raw)
	}
}

// BenchmarkDiagnostics is one diagnostics pass over a 5,000-line document
// (split, dangerous lint, unknown tables), as after each change.
func BenchmarkDiagnostics(b *testing.B) {
	var lines []string
	for i := 0; i < 1000; i++ {
		lines = append(lines, "SELECT e.emp_no, e.first_name", "FROM Employees e", "JOIN departments d ON d.id = e.dept",
			"WHERE e.emp_no = "+itoa(i), "  AND d.name = 'x';")
	}
	text := strings.Join(lines, "\n")
	cache := NewCache(shopSnapshot())
	b.ResetTimer()
	for b.Loop() {
		diagnostics(newDocument(testURI, text), cache, utf8Encoding, true, "dev")
	}
}
