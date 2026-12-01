package main

import (
	"bytes"
	"encoding/json"
	"strings"
	"testing"
)

func runAnalyzeJSON(t *testing.T, body string) map[string]any {
	t.Helper()
	var out bytes.Buffer
	if code := run([]string{"analyze"}, strings.NewReader(body), &out, &bytes.Buffer{}); code != 0 {
		t.Fatalf("exit code = %d, output %s", code, out.String())
	}
	var resp map[string]any
	if err := json.Unmarshal(out.Bytes(), &resp); err != nil {
		t.Fatalf("failed to decode %q: %v", out.String(), err)
	}
	return resp
}

func TestAnalyzeSplitsAndClassifies(t *testing.T) {
	resp := runAnalyzeJSON(t, `{"text":"select * from t;\nupdate t set a = 1;","cursor":{"line":2,"col":0},"auto_limit":50}`)

	stmts := resp["statements"].([]any)
	if len(stmts) != 2 {
		t.Fatalf("statements = %v", stmts)
	}
	if got := resp["cursor_index"]; got != float64(1) {
		t.Errorf("cursor_index = %v, want 1", got)
	}

	sel := stmts[0].(map[string]any)
	want := map[string]any{
		"text": "select * from t", "start_line": float64(1), "start_col": float64(0), "end_line": float64(1),
		"first_keyword": "SELECT", "is_write": false, "schema_change": false,
		"limit":  map[string]any{"status": "added", "sql": "select * from t LIMIT 50"},
		"tables": []any{"t"},
	}
	assertJSON(t, sel, want)

	upd := stmts[1].(map[string]any)
	want = map[string]any{
		"text": "update t set a = 1", "start_line": float64(2), "start_col": float64(0), "end_line": float64(2),
		"first_keyword": "UPDATE", "is_write": true, "schema_change": false,
		"dangerous": map[string]any{
			"keyword": "UPDATE", "table": "t", "pos": float64(1),
			"message": "UPDATE without WHERE affects every row in t",
		},
		"limit":  map[string]any{"sql": "update t set a = 1"},
		"tables": []any{"t"},
	}
	assertJSON(t, upd, want)
}

func assertJSON(t *testing.T, got, want map[string]any) {
	t.Helper()
	g, _ := json.Marshal(got)
	w, _ := json.Marshal(want)
	if string(g) != string(w) {
		t.Errorf("got  %s\nwant %s", g, w)
	}
}

func TestAnalyzeBlank(t *testing.T) {
	resp := runAnalyzeJSON(t, `{"text":"-- nothing\n  ","cursor":{"line":1,"col":0}}`)
	if stmts := resp["statements"].([]any); len(stmts) != 0 {
		t.Errorf("statements = %v, want []", stmts)
	}
	if _, ok := resp["cursor_index"]; ok {
		t.Errorf("cursor_index = %v, want none", resp["cursor_index"])
	}
}

func TestAnalyzePreSplitStatements(t *testing.T) {
	// Pre-split statements win over text; blank ones are dropped and every
	// fact comes from the statement's own text.
	resp := runAnalyzeJSON(t, `{"text":"ignored","statements":[
		{"text":"-- c","start_line":1,"start_col":0,"end_line":1},
		{"text":"-- fix\nCREATE TABLE x (a int)","start_line":3,"start_col":2,"end_line":4},
		{"text":"select 1; delete from t","start_line":5,"start_col":0,"end_line":5}
	],"cursor":{"line":2}}`)

	stmts := resp["statements"].([]any)
	if len(stmts) != 2 {
		t.Fatalf("statements = %v", stmts)
	}
	ddl := stmts[0].(map[string]any)
	if ddl["start_line"] != float64(3) || ddl["start_col"] != float64(2) || ddl["schema_change"] != true ||
		ddl["implicit_commit"] != "CREATE" || ddl["first_keyword"] != "CREATE" {
		t.Errorf("ddl = %v", ddl)
	}
	multi := stmts[1].(map[string]any)
	if d, _ := multi["dangerous"].(map[string]any); d == nil || d["keyword"] != "DELETE" {
		t.Errorf("dangerous = %v, want the DELETE inside the text", multi["dangerous"])
	}
	if got := resp["cursor_index"]; got != float64(0) {
		t.Errorf("cursor_index = %v, want 0 (the next statement)", got)
	}
}

func TestAnalyzeExplicitLimitAndNoAutoLimit(t *testing.T) {
	resp := runAnalyzeJSON(t, `{"text":"select 1 limit 5; select 2"}`)
	stmts := resp["statements"].([]any)
	if l := stmts[0].(map[string]any)["limit"].(map[string]any); l["status"] != "explicit" {
		t.Errorf("limit = %v", l)
	}
	if l := stmts[1].(map[string]any)["limit"].(map[string]any); l["status"] != nil || l["sql"] != "select 2" {
		t.Errorf("limit = %v, want unchanged with auto_limit 0", l)
	}
}

func TestAnalyzeInvalidRequest(t *testing.T) {
	var out bytes.Buffer
	if code := run([]string{"analyze"}, strings.NewReader(`{"text": 5}`), &out, &bytes.Buffer{}); code != 1 {
		t.Fatalf("exit code = %d, want 1", code)
	}
	if !strings.Contains(out.String(), `"error"`) {
		t.Errorf("output = %s, want an error", out.String())
	}
}

func TestVersionListsAnalyze(t *testing.T) {
	var out bytes.Buffer
	run([]string{"version", "--json"}, strings.NewReader(""), &out, &bytes.Buffer{})
	if !strings.Contains(out.String(), `"analyze"`) {
		t.Errorf("version --json = %s, want analyze listed", out.String())
	}
}

func TestAnalyzeManyStatementsKeepsOrder(t *testing.T) {
	var sb strings.Builder
	for i := 0; i < 500; i++ {
		if i%7 == 0 {
			sb.WriteString("delete from t;\n")
		} else {
			sb.WriteString("select " + strings.Repeat("x", i%5+1) + " from t;\n")
		}
	}
	resp := analyze(&analyzeRequest{Text: sb.String(), AutoLimit: 10})
	if len(resp.Statements) != 500 {
		t.Fatalf("got %d statements", len(resp.Statements))
	}
	for i, s := range resp.Statements {
		if s.StartLine != i+1 {
			t.Fatalf("statement %d starts on line %d", i, s.StartLine)
		}
		if (i%7 == 0) != (s.Dangerous != nil) {
			t.Fatalf("statement %d (%q): dangerous = %v", i, s.Text, s.Dangerous)
		}
	}
}
