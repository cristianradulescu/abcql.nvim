package sqlcontext

import (
	"reflect"
	"testing"
)

// The cases of the former tests/abcql/lsp/parser_spec.lua.

func TestPartialWord(t *testing.T) {
	cases := map[string]string{"SELECT us": "us", "SELECT user_na": "user_na", "SELECT ": "", "": "", "SELECT `na": "na"}
	for in, want := range cases {
		if got := PartialWord(in); got != want {
			t.Errorf("PartialWord(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestIsAfterTableKeyword(t *testing.T) {
	for _, in := range []string{"SELECT * FROM ", "SELECT * FROM users JOIN ", "SELECT * FROM users LEFT JOIN ", "UPDATE ", "select * from "} {
		if !IsAfterTableKeyword(in) {
			t.Errorf("IsAfterTableKeyword(%q) = false", in)
		}
	}
	if IsAfterTableKeyword("SELECT ") {
		t.Error("SELECT is not a table keyword")
	}
}

func TestIsAfterColumnKeyword(t *testing.T) {
	for _, in := range []string{"SELECT ", "SELECT * FROM users WHERE ", "SELECT * FROM users ORDER BY ", "SELECT name, ", "select "} {
		if !IsAfterColumnKeyword(in) {
			t.Errorf("IsAfterColumnKeyword(%q) = false", in)
		}
	}
	if IsAfterColumnKeyword("FROM ") {
		t.Error("FROM is not a column keyword")
	}
}

func TestParseContext(t *testing.T) {
	cases := []struct {
		name  string
		text  string
		col   int
		full  string
		want  Context
		check func(Context) bool
	}{
		{name: "USE", text: "USE my", col: 7, want: Context{Type: Database, Partial: "my", Clause: "USE"}},
		{name: "FROM", text: "SELECT * FROM us", col: 17, want: Context{Type: Table, Partial: "us", Clause: "FROM"}},
		{name: "DESCRIBE", text: "DESCRIBE us", col: 12, want: Context{Type: Table, Partial: "us", Clause: "DESCRIBE"}},
		{name: "SHOW CREATE TABLE", text: "SHOW CREATE TABLE us", col: 21, want: Context{Type: Table, Partial: "us", Clause: "SHOW CREATE TABLE"}},
		{name: "database qualifier", text: "SELECT * FROM mydb.us", col: 22, want: Context{Type: Table, Database: "mydb", Partial: "us", Clause: "FROM"}},
		{name: "SELECT", text: "SELECT na", col: 10, want: Context{Type: Column, Partial: "na", Clause: "SELECT"}},
		{name: "table qualifier", text: "SELECT users.na", col: 16, want: Context{Type: Column, Table: "users", Partial: "na", Clause: "SELECT"}},
		{name: "WHERE", text: "SELECT * FROM users WHERE na", col: 29, want: Context{Type: Column, Partial: "na", Clause: "WHERE"}},
		{name: "keyword by default", text: "SEL", col: 4, want: Context{Type: Keyword, Partial: "SEL"}},
		{name: "empty partial", text: "SELECT ", col: 8, want: Context{Type: Column, Partial: "", Clause: "SELECT"}},

		// alias resolution
		{name: "alias", text: "WHERE u.na", col: 11, full: "SELECT * FROM users u WHERE u.na",
			want: Context{Type: Column, Table: "users", Partial: "na", ResolvedFromAlias: "u", Clause: "WHERE"}},
		{name: "alias with database", text: "WHERE u.na", col: 11, full: "SELECT * FROM mydb.users u WHERE u.na",
			want: Context{Type: Column, Table: "users", Database: "mydb", Partial: "na", ResolvedFromAlias: "u", Clause: "WHERE"}},
		{name: "non-aliased qualifier", text: "WHERE users.na", col: 15, full: "SELECT * FROM users WHERE users.na",
			want: Context{Type: Column, Table: "users", Partial: "na", Clause: "WHERE"}},
		{name: "no full query", text: "WHERE u.na", col: 11,
			want: Context{Type: Column, Table: "u", Partial: "na", Clause: "WHERE"}},
		{name: "multi-table alias", text: "WHERE o.am", col: 11, full: "SELECT * FROM users u JOIN orders o WHERE o.am",
			want: Context{Type: Column, Table: "orders", Partial: "am", ResolvedFromAlias: "o", Clause: "WHERE"}},

		// clause-based context
		{name: "comma in FROM", text: "SELECT * FROM a, b", col: 19, want: Context{Type: Table, Partial: "b", Clause: "FROM"}},
		{name: "across lines", text: "SELECT\n  emp_no,\n  fi", col: 22, want: Context{Type: Column, Partial: "fi", Clause: "SELECT"}},
		{name: "backticks", text: "SELECT `users`.`na", col: 19, want: Context{Type: Column, Table: "users", Partial: "na", Clause: "SELECT"}},
		{name: "INSERT INTO clause", text: "INSERT INTO t", col: 14, want: Context{Type: Table, Partial: "t", Clause: "INSERT INTO"}},
	}
	for _, c := range cases {
		if got := ParseContext(c.text, c.col, c.full); got != c.want {
			t.Errorf("%s: ParseContext(%q, %d) = %+v, want %+v", c.name, c.text, c.col, got, c.want)
		}
	}

	if got := ParseContext("SELECT * FROM t ORDER BY x DESC ", 33, ""); got.Type == Table {
		t.Errorf("DESC in ORDER BY is not a table clause: %+v", got)
	}
}

func TestIsSQLKeyword(t *testing.T) {
	for _, kw := range []string{"WHERE", "JOIN", "SELECT", "NULL"} {
		if !IsSQLKeyword(kw) {
			t.Errorf("%s should be a keyword", kw)
		}
	}
	for _, w := range []string{"users", "u", "myalias", "where"} {
		if IsSQLKeyword(w) {
			t.Errorf("%s should not be a keyword", w)
		}
	}
}

func TestTableAliases(t *testing.T) {
	cases := []struct {
		text string
		want []Alias
	}{
		{"SELECT * FROM users AS u", []Alias{{Table: "users", Alias: "u"}}},
		{"SELECT * FROM users u", []Alias{{Table: "users", Alias: "u"}}},
		{"SELECT * FROM users u JOIN orders o", []Alias{{Table: "users", Alias: "u"}, {Table: "orders", Alias: "o"}}},
		{"SELECT * FROM mydb.users AS u", []Alias{{Table: "users", Alias: "u", Database: "mydb"}}},
		{"SELECT * FROM users u LEFT JOIN orders o", []Alias{{Table: "users", Alias: "u"}, {Table: "orders", Alias: "o"}}},
		{"select * from users u", []Alias{{Table: "users", Alias: "u"}}},
		{"SELECT * FROM users WHERE id = 1", []Alias{}},
		{"SELECT * FROM users AS u JOIN orders o JOIN products AS p",
			[]Alias{{Table: "users", Alias: "u"}, {Table: "orders", Alias: "o"}, {Table: "products", Alias: "p"}}},
		{"SELECT * FROM users", []Alias{}},
		{"SELECT * FROM users u WHERE u.id = 1", []Alias{{Table: "users", Alias: "u"}}},
	}
	for _, c := range cases {
		got := TableAliases(c.text)
		if len(got) == 0 && len(c.want) == 0 {
			continue
		}
		if !reflect.DeepEqual(got, c.want) {
			t.Errorf("TableAliases(%q) = %+v, want %+v", c.text, got, c.want)
		}
	}
}

func TestResolveAlias(t *testing.T) {
	cases := []struct {
		alias, query, table, database string
		ok                            bool
	}{
		{"u", "SELECT * FROM users u WHERE u.id = 1", "users", "", true},
		{"u", "SELECT * FROM mydb.users u", "users", "mydb", true},
		{"u", "SELECT * FROM users u JOIN orders o", "users", "", true},
		{"o", "SELECT * FROM users u JOIN orders o", "orders", "", true},
		{"unknown", "SELECT * FROM users u", "", "", false},
		{"U", "SELECT * FROM users u", "users", "", true},
	}
	for _, c := range cases {
		table, database, ok := ResolveAlias(c.alias, c.query)
		if table != c.table || database != c.database || ok != c.ok {
			t.Errorf("ResolveAlias(%q, %q) = %q, %q, %v", c.alias, c.query, table, database, ok)
		}
	}
}

func TestIdentifierAt(t *testing.T) {
	got := IdentifierAt("SELECT e.emp_no FROM Employees e", 11)
	want := &Identifier{Name: "emp_no", Qualifier: "e", StartCol: 7, EndCol: 15}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("IdentifierAt = %+v, want %+v", got, want)
	}
	if got := IdentifierAt("SELECT  x", 6); got != nil {
		t.Errorf("IdentifierAt on white space = %+v", got)
	}
	if got := IdentifierAt("SELECT x", 20); got != nil {
		t.Errorf("IdentifierAt past the end = %+v", got)
	}
}

func TestLastJoinedTable(t *testing.T) {
	got := LastJoinedTable("SELECT * FROM a x JOIN b y ON x.i = y.i LEFT JOIN shop.`c` AS z ON ")
	if want := (&Joined{Table: "c", Database: "shop", Alias: "z"}); !reflect.DeepEqual(got, want) {
		t.Errorf("LastJoinedTable = %+v, want %+v", got, want)
	}
	if got := LastJoinedTable("SELECT * FROM a JOIN b ON "); got == nil || got.Alias != "" || got.Table != "b" {
		t.Errorf("keyword after the table is no alias: %+v", got)
	}
	if got := LastJoinedTable("SELECT * FROM a JOIN b"); got == nil || got.Alias != "" {
		t.Errorf("missing alias: %+v", got)
	}
	if got := LastJoinedTable("SELECT * FROM a"); got != nil {
		t.Errorf("no JOIN: %+v", got)
	}
}
