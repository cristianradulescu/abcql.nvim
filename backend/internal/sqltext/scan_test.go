package sqltext

import (
	"reflect"
	"strings"
	"testing"
)

func texts(stmts []Statement) []string {
	out := []string{}
	for _, s := range stmts {
		out = append(out, s.Text)
	}
	return out
}

func TestScan(t *testing.T) {
	cases := []struct {
		name string
		text string
		want []Statement
	}{
		{"splits on semicolons at end of line", "select 1;\nselect 2;", []Statement{
			{"select 1", 1, 0, 1}, {"select 2", 2, 0, 2},
		}},
		{"splits multiple statements on one line", "select 1; select 2;", []Statement{
			{"select 1", 1, 0, 1}, {"select 2", 1, 10, 1},
		}},
		{"handles escaped and doubled quotes", `select 'it''s; fine', 'back\'; slash'; select 2`, []Statement{
			{`select 'it''s; fine', 'back\'; slash'`, 1, 0, 1}, {"select 2", 1, 39, 1},
		}},
		{"keeps a trailing statement without semicolon", "select 1;\n\nselect 2", []Statement{
			{"select 1", 1, 0, 1}, {"select 2", 3, 0, 3},
		}},
		{"skips comment-only and blank chunks", "-- header\n\n;\n/* nothing */;\nselect 1;", []Statement{
			{"select 1", 5, 0, 5},
		}},
		{"points start_line at the first non-blank line", "select 1;\n\n\nselect\n  2;", []Statement{
			{"select 1", 1, 0, 1}, {"select\n  2", 4, 0, 5},
		}},
		{"records the column where each statement starts", "DELETE FROM t WHERE id=1; DELETE FROM t;\n  /* c */ SELECT 1", []Statement{
			{"DELETE FROM t WHERE id=1", 1, 0, 1}, {"DELETE FROM t", 1, 26, 1}, {"SELECT 1", 2, 10, 2},
		}},
		{"empty", "", []Statement{}},
		{"unterminated string runs to the end", "select 'a; b", []Statement{{"select 'a; b", 1, 0, 1}}},
		{"unterminated block comment", "select 1 /* ; ", []Statement{{"select 1 /* ;", 1, 0, 1}}},
		{"multi-byte text keeps byte columns", "select 'é'; select 2", []Statement{
			{"select 'é'", 1, 0, 1}, {"select 2", 1, 13, 1},
		}},
	}
	for _, c := range cases {
		got := Scan(c.text)
		if !reflect.DeepEqual(got, c.want) {
			t.Errorf("%s: Scan(%q) = %#v, want %#v", c.name, c.text, got, c.want)
		}
	}
}

func TestScanIgnoresSemicolonsInLiterals(t *testing.T) {
	sql := strings.Join([]string{
		"select 'a;b', \"c;d\", `e;f` -- trailing; comment",
		"from t /* block; comment */;",
		"# hash; comment",
		"select 2;",
	}, "\n")
	stmts := Scan(sql)
	if len(stmts) != 2 {
		t.Fatalf("got %d statements: %q", len(stmts), texts(stmts))
	}
	if !strings.Contains(stmts[0].Text, "'a;b'") || stmts[0].StartLine != 1 || stmts[0].EndLine != 2 {
		t.Errorf("first statement = %#v", stmts[0])
	}
	if stmts[1].Text != "select 2" || stmts[1].StartLine != 4 {
		t.Errorf("second statement = %#v", stmts[1])
	}
}

func TestAtLine(t *testing.T) {
	stmts := Scan("select 1;\n\nselect\n2;\n\n\nselect 3;")
	cases := map[int]string{
		4:  "select\n2", // contains the line
		2:  "select\n2", // blank line: the following statement
		6:  "select 3",
		99: "", // past the last statement
	}
	for line, want := range cases {
		got := ""
		if i := AtLine(stmts, line); i >= 0 {
			got = stmts[i].Text
		}
		if got != want {
			t.Errorf("AtLine(%d) = %q, want %q", line, got, want)
		}
	}
}

func TestSkipLiteral(t *testing.T) {
	cases := []struct {
		text string
		i    int
		want int
		ok   bool
	}{
		{"'abc' x", 0, 5, true},
		{"'a''b' x", 0, 6, true},
		{`'a\'b' x`, 0, 6, true},
		{"`a\\`x", 0, 4, true}, // no backslash escapes in identifiers
		{"-- c\nx", 0, 4, true},
		{"# c", 0, 3, true},
		{"/* c */x", 0, 7, true},
		{"/* c", 0, 4, true},
		{"/*/", 0, 3, true},
		{"select", 0, 0, false},
		{"-x", 0, 0, false},
		{"x", 1, 0, false},
	}
	for _, c := range cases {
		got, ok := SkipLiteral(c.text, c.i)
		if got != c.want || ok != c.ok {
			t.Errorf("SkipLiteral(%q, %d) = %d, %v; want %d, %v", c.text, c.i, got, ok, c.want, c.ok)
		}
	}
}

func TestStripLeadingComments(t *testing.T) {
	cases := map[string]string{
		"  select 1":                  "select 1",
		"-- a\n# b\n/* c */ select 1": "select 1",
		"/* a */-- b\n\n  update t":   "update t",
		"-- only":                     "",
		"/* unterminated select":      "/* unterminated select",
		"\v\f\r\t select":             "select",
		"select 1 -- trailing":        "select 1 -- trailing",
	}
	for in, want := range cases {
		if got := StripLeadingComments(in); got != want {
			t.Errorf("StripLeadingComments(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestIsBlank(t *testing.T) {
	for _, sql := range []string{"", "  \n", "-- c", "/* c */ -- d\n"} {
		if !IsBlank(sql) {
			t.Errorf("IsBlank(%q) = false", sql)
		}
	}
	for _, sql := range []string{"select 1", "/* open", "-- c\n;"} {
		if IsBlank(sql) {
			t.Errorf("IsBlank(%q) = true", sql)
		}
	}
}
