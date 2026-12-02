package export

import (
	"encoding/json"
	"reflect"
	"strings"
	"testing"
)

// The cases of the former tests/abcql/export/*_spec.lua.

func run(t *testing.T, req Request) ([]string, error) {
	t.Helper()
	res, err := Export(&req)
	if err != nil {
		return nil, err
	}
	return res.Lines, nil
}

func rowsOf(rows ...[]any) [][]any { return append([][]any{}, rows...) }

func mustLines(t *testing.T, req Request, want ...string) {
	t.Helper()
	got, err := run(t, req)
	if err != nil {
		t.Fatalf("%s: %v", req.Format, err)
	}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("%s:\n got %q\nwant %q", req.Format, got, want)
	}
}

func mustFail(t *testing.T, req Request, want string) {
	t.Helper()
	if _, err := run(t, req); err == nil || (want != "" && err.Error() != want) {
		t.Errorf("%s: error %v, want %q", req.Format, err, want)
	}
}

func TestCSV(t *testing.T) {
	h := []string{"id", "name", "email"}
	mustLines(t, Request{Format: "csv", Headers: h, Rows: rowsOf(
		[]any{"1", "John Doe", "john@example.com"}, []any{"2", "Jane Smith", "jane@example.com"})},
		"id,name,email", "1,John Doe,john@example.com", "2,Jane Smith,jane@example.com")
	h = []string{"id", "v"}
	mustLines(t, Request{Format: "csv", Headers: h, Rows: rowsOf([]any{"1", "123 Main St, Apt 4"})}, "id,v", `1,"123 Main St, Apt 4"`)
	mustLines(t, Request{Format: "csv", Headers: h, Rows: rowsOf([]any{"1", `He said "hello"`})}, "id,v", `1,"He said ""hello"""`)
	mustLines(t, Request{Format: "csv", Headers: h, Rows: rowsOf([]any{"1", "line1\nline2"})}, "id,v", "1,\"line1\nline2\"")
	mustLines(t, Request{Format: "csv", Headers: h, Rows: rowsOf()}, "id,v")
	mustLines(t, Request{Format: "csv", Headers: h, Rows: rowsOf([]any{"1", nil}, []any{"2"})}, "id,v", "1,", "2,")
	mustFail(t, Request{Format: "csv", Rows: rowsOf()}, "Results missing headers")
	mustFail(t, Request{Format: "csv", Headers: h}, "Results missing rows")
}

func TestTSV(t *testing.T) {
	h := []string{"id", "name", "email"}
	mustLines(t, Request{Format: "tsv", Headers: h, Rows: rowsOf(
		[]any{"1", "John Doe", "john@example.com"}, []any{"2", "Jane Smith", "jane@example.com"})},
		"id\tname\temail", "1\tJohn Doe\tjohn@example.com", "2\tJane Smith\tjane@example.com")
	h = []string{"id", "v"}
	mustLines(t, Request{Format: "tsv", Headers: h, Rows: rowsOf([]any{"1", "text\twith\ttabs"})}, "id\tv", "1\ttext with tabs")
	mustLines(t, Request{Format: "tsv", Headers: h, Rows: rowsOf([]any{"1", "line1\nline2"})}, "id\tv", "1\tline1 line2")
	mustLines(t, Request{Format: "tsv", Headers: h, Rows: rowsOf([]any{"1", "line1\r\nline2"})}, "id\tv", "1\tline1  line2")
	mustLines(t, Request{Format: "tsv", Headers: h, Rows: rowsOf()}, "id\tv")
	mustLines(t, Request{Format: "tsv", Headers: h, Rows: rowsOf([]any{"1", nil})}, "id\tv", "1\t")
	mustFail(t, Request{Format: "tsv", Rows: rowsOf()}, "Results missing headers")
	mustFail(t, Request{Format: "tsv", Headers: h}, "Results missing rows")
}

func TestJSON(t *testing.T) {
	mustLines(t, Request{Format: "json", Headers: []string{"id", "name"}, Rows: rowsOf([]any{"1", "John"}, []any{"2", nil})},
		"[", "  {", `    "id": "1",`, `    "name": "John"`, "  },", "  {", `    "id": "2",`, `    "name": null`, "  }", "]")
	mustLines(t, Request{Format: "json", Headers: []string{"id"}, Rows: rowsOf()}, "[]")

	special := []string{`text with "quotes"`, "text with\nnewline", "text with\ttab", `text\with\backslash`, "<é&>\x01\x7f"}
	var rows [][]any
	for _, s := range special {
		rows = append(rows, []any{s})
	}
	lines, err := run(t, Request{Format: "json", Headers: []string{"text"}, Rows: rows})
	if err != nil {
		t.Fatal(err)
	}
	var parsed []map[string]string
	if err := json.Unmarshal([]byte(strings.Join(lines, "\n")), &parsed); err != nil {
		t.Fatalf("invalid JSON: %v\n%s", err, strings.Join(lines, "\n"))
	}
	for i, s := range special {
		if parsed[i]["text"] != s {
			t.Errorf("row %d: %q, want %q", i, parsed[i]["text"], s)
		}
	}
	if !strings.Contains(strings.Join(lines, "\n"), `"<é&>\u0001\u007f"`) {
		t.Errorf("non-ASCII and HTML characters are kept, control characters escaped: %q", lines)
	}

	// A header with a quote or a backslash still gives valid JSON (the Lua+jq export failed).
	lines, err = run(t, Request{Format: "json", Headers: []string{`a"b`, `c\d`}, Rows: rowsOf([]any{"1", "2"})})
	if err != nil {
		t.Fatal(err)
	}
	var odd []map[string]string
	if err := json.Unmarshal([]byte(strings.Join(lines, "\n")), &odd); err != nil || odd[0][`a"b`] != "1" || odd[0][`c\d`] != "2" {
		t.Errorf("odd headers: %v %q", err, lines)
	}

	// Columns keep their order; a repeated header keeps its first position and its last value (like jq).
	mustLines(t, Request{Format: "json", Headers: []string{"z", "id", "a", "id"}, Rows: rowsOf([]any{"1", "2", "3", "4"})},
		"[", "  {", `    "z": "1",`, `    "id": "4",`, `    "a": "3"`, "  }", "]")
	mustFail(t, Request{Format: "json", Headers: []string{"id"}}, "Results missing rows")
}

func TestMarkdown(t *testing.T) {
	mustLines(t, Request{Format: "markdown", Headers: []string{"id", "name"}, Rows: rowsOf([]any{"1", "alice"}, []any{"22", "bo"})},
		"| id  | name  |", "| --- | ----- |", "| 1   | alice |", "| 22  | bo    |")
	lines, _ := run(t, Request{Format: "markdown", Headers: []string{"v"}, Rows: rowsOf([]any{"a|b"}, []any{"x\r\ny\nz"})})
	if lines[2] != `| a\|b        |` || lines[3] != "| x<br>y<br>z |" {
		t.Errorf("escaping: %q", lines)
	}
	lines, _ = run(t, Request{Format: "markdown", Headers: []string{"a", "b"}, Rows: rowsOf([]any{"NULL"})})
	if lines[2] != "| NULL | NULL |" {
		t.Errorf("NULLs: %q", lines)
	}
	lines, _ = run(t, Request{Format: "markdown", Headers: []string{"n"}, Rows: rowsOf([]any{"héllo"}, []any{"日本"})})
	if lines[2] != "| héllo |" || lines[3] != "| 日本  |" {
		t.Errorf("display width: %q", lines)
	}
	mustLines(t, Request{Format: "markdown", Headers: []string{"a"}, Rows: rowsOf()}, "| a   |", "| --- |")
}

func TestRows(t *testing.T) {
	v := []string{"v"}
	mustLines(t, Request{Format: "rows", Headers: v, Rows: rowsOf([]any{"1"}, []any{"it's"}, []any{"c"})}, "1", "it's", "c")
	mustLines(t, Request{Format: "rows", Headers: v, Rows: rowsOf([]any{"a"}, []any{"NULL"}, []any{nil}, []any{"b"})}, "a", "b")
	mustLines(t, Request{Format: "rows", Headers: []string{"id", "name"}, Rows: rowsOf([]any{"1", "a"}, []any{"2", "b"})}, "1", "a", "2", "b")
	mustLines(t, Request{Format: "rows", Headers: v, Rows: rowsOf([]any{"a\nb\r\nc"})}, "a b c")
	mustFail(t, Request{Format: "rows", Headers: v, Rows: rowsOf([]any{"NULL"})}, "No non-NULL values")
}

func TestValues(t *testing.T) {
	v := []string{"v"}
	mustLines(t, Request{Format: "values", Headers: v, Rows: rowsOf([]any{"1"}, []any{"2"}, []any{"-3.5"})}, "1, 2, -3.5")
	mustLines(t, Request{Format: "values", Headers: v, Rows: rowsOf([]any{"a"}, []any{"it's"})}, "'a', 'it''s'")
	mustLines(t, Request{Format: "values", Headers: v, Rows: rowsOf([]any{"1"}, []any{"x"})}, "'1', 'x'")
	mustLines(t, Request{Format: "values", Headers: v, Rows: rowsOf([]any{"007"}, []any{"8"})}, "'007', '8'")
	mustLines(t, Request{Format: "values", Headers: v, Rows: rowsOf([]any{"1"}, []any{"NULL"}, []any{"2"})}, "1, 2")
	mustLines(t, Request{Format: "values", Headers: []string{"id", "name"}, Rows: rowsOf([]any{"1", "a"})}, "'1', 'a'")
	mustFail(t, Request{Format: "values", Headers: v, Rows: rowsOf([]any{"NULL"})}, "No non-NULL values")
	// Quoted like insert's strings: a backslash can't end the literal pasted into a MySQL query.
	inject := rowsOf([]any{`\' OR 1=1 -- `}, []any{`C:\x`})
	for engine, want := range map[string]string{
		"mysql":  `'\\'' OR 1=1 -- ', 'C:\\x'`,
		"":       `'\\'' OR 1=1 -- ', 'C:\\x'`,
		"sqlite": `'\'' OR 1=1 -- ', 'C:\x'`,
	} {
		mustLines(t, Request{Format: "values", Headers: v, Rows: inject, Engine: engine}, want)
	}
	if res, _ := Export(&Request{Format: "values", Headers: v, Rows: rowsOf([]any{"1"})}); !res.Charwise {
		t.Error("values pastes inline")
	}
}

func TestIsNumber(t *testing.T) {
	for s, want := range map[string]bool{"1": true, "-3.5": true, "0": true, "0.5": true, "-0.25": true, "10.": true,
		"007": false, "00": false, "1e5": false, "": false, "-": false, "x": false, "1.2.3": false} {
		if IsNumber(s) != want {
			t.Errorf("IsNumber(%q) = %v", s, !want)
		}
	}
}

var people = rowsOf([]any{"1", "O'Brien", "NULL"}, []any{"2", "x", "007"})
var peopleHeaders = []string{"id", "name", "note"}

func TestInsert(t *testing.T) {
	mustLines(t, Request{Format: "insert", Headers: peopleHeaders, Rows: people, Table: "users"},
		"INSERT INTO users (id, name, note)", "VALUES", "  (1, 'O''Brien', NULL),", "  (2, 'x', '007');")
	lines, _ := run(t, Request{Format: "insert", Headers: peopleHeaders, Rows: people})
	if lines[0] != "INSERT INTO <table> (id, name, note)" {
		t.Errorf("placeholder: %q", lines[0])
	}
	lines, _ = run(t, Request{Format: "insert", Headers: []string{"a b"}, Rows: rowsOf([]any{"1"}), Table: "t", Engine: "mysql"})
	if lines[0] != "INSERT INTO `t` (`a b`)" {
		t.Errorf("mysql identifiers: %q", lines[0])
	}
	lines, _ = run(t, Request{Format: "insert", Headers: []string{"a b"}, Rows: rowsOf([]any{"1"}), Table: "t", Engine: "sqlite"})
	if lines[0] != `INSERT INTO "t" ("a b")` {
		t.Errorf("sqlite identifiers: %q", lines[0])
	}
	path := rowsOf([]any{`C:\x`})
	for engine, want := range map[string]string{"mysql": `  ('C:\\x');`, "sqlite": `  ('C:\x');`, "": `  ('C:\\x');`} {
		lines, _ = run(t, Request{Format: "insert", Headers: []string{"p"}, Rows: path, Table: "t", Engine: engine})
		if lines[2] != want {
			t.Errorf("%q backslashes: %q, want %q", engine, lines[2], want)
		}
	}
	lines, _ = run(t, Request{Format: "insert", Headers: []string{"b", "c"}, Rows: rowsOf([]any{"0xCAFE", nil})})
	if lines[2] != "  (0xCAFE, NULL);" {
		t.Errorf("hex and null: %q", lines[2])
	}
	mustFail(t, Request{Format: "insert", Headers: []string{"a"}, Rows: rowsOf()}, "No rows to insert")
	mustFail(t, Request{Format: "insert", Headers: []string{"a"}, Rows: rowsOf([]any{"1"}), Engine: "oracle"}, `unsupported engine "oracle"`)
}

func TestUpdate(t *testing.T) {
	req := func(table string, keys ...int) Request {
		return Request{Format: "update", Headers: peopleHeaders, Rows: people, Table: table, KeyColumns: keys}
	}
	mustLines(t, req("users", 0),
		"UPDATE users SET name = 'O''Brien', note = NULL WHERE id = 1;",
		"UPDATE users SET name = 'x', note = '007' WHERE id = 2;")
	first := func(r Request) string {
		lines, err := run(t, r)
		if err != nil {
			t.Fatal(err)
		}
		return lines[0]
	}
	if got := first(req("t", 1)); got != "UPDATE t SET id = 1, note = NULL WHERE name = 'O''Brien';" {
		t.Errorf("middle key: %s", got)
	}
	if got := first(req("t", 2)); got != "UPDATE t SET id = 1, name = 'O''Brien' WHERE note IS NULL;" {
		t.Errorf("NULL key: %s", got)
	}
	if got := first(Request{Format: "update", Headers: []string{"id", "name"}, Rows: rowsOf([]any{"1", "x"}), KeyColumns: []int{0}}); got != "UPDATE <table> SET name = 'x' WHERE id = 1;" {
		t.Errorf("placeholder: %s", got)
	}
	if got := first(Request{Format: "update", Headers: []string{"id", "a b"}, Rows: rowsOf([]any{"1", "x"}), Table: "t", Engine: "mysql", KeyColumns: []int{0}}); got != "UPDATE `t` SET `a b` = 'x' WHERE `id` = 1;" {
		t.Errorf("quoted: %s", got)
	}
	mustLines(t, req("t", 0, 2),
		"UPDATE t SET name = 'O''Brien' WHERE id = 1 AND note IS NULL;",
		"UPDATE t SET name = 'x' WHERE id = 2 AND note = '007';")
	if got := first(req("t", 0, 0)); got != "UPDATE t SET name = 'O''Brien', note = NULL WHERE id = 1;" {
		t.Errorf("key picked twice: %s", got)
	}
	mustFail(t, req("t", 0, 1, 2), "Nothing to update besides the WHERE columns")
	mustFail(t, req("t"), "No WHERE column selected")
	mustFail(t, req("t", 5), "No WHERE column selected")
	mustFail(t, Request{Format: "update", Headers: []string{"id"}, Rows: rowsOf([]any{"1"}), KeyColumns: []int{0}}, "Nothing to update besides the WHERE columns")
	mustFail(t, Request{Format: "update", Headers: peopleHeaders, Rows: rowsOf(), KeyColumns: []int{0}}, "No rows to update")
}

func TestFormats(t *testing.T) {
	var names []string
	ext := map[string]string{}
	for _, f := range Formats() {
		names = append(names, f.Name)
		ext[f.Name] = f.Extension
	}
	want := []string{"csv", "insert", "json", "markdown", "rows", "tsv", "update", "values"}
	if !reflect.DeepEqual(names, want) {
		t.Errorf("formats %v", names)
	}
	if ext["markdown"] != "md" || ext["insert"] != "sql" || ext["update"] != "sql" || ext["csv"] != "csv" {
		t.Errorf("extensions %v", ext)
	}
	mustFail(t, Request{Format: "nope", Headers: []string{}, Rows: rowsOf()},
		"Unknown export format 'nope'. Available formats: csv, insert, json, markdown, rows, tsv, update, values")
}

func TestDisplayWidth(t *testing.T) {
	for s, want := range map[string]int{"abc": 3, "héllo": 5, "日本": 4, "e\u0301": 1, "😀": 2, "": 0} {
		if got := DisplayWidth(s); got != want {
			t.Errorf("DisplayWidth(%q) = %d, want %d", s, got, want)
		}
	}
}

// With typed_nulls only a null cell is SQL NULL; the text "NULL" is a value.
func TestTypedNulls(t *testing.T) {
	h := []string{"id", "v"}
	typed := func(format string, rows ...[]any) Request {
		return Request{Format: format, Headers: h, Rows: rowsOf(rows...), TypedNulls: true, Engine: "mysql", Table: "t"}
	}
	mustLines(t, typed("csv", []any{"1", nil}, []any{"2", "NULL"}), "id,v", "1,NULL", "2,NULL")
	mustLines(t, typed("tsv", []any{"1", nil}), "id\tv", "1\tNULL")
	mustLines(t, typed("json", []any{"1", nil}, []any{"2", "NULL"}),
		"[", "  {", `    "id": "1",`, `    "v": null`, "  },", "  {", `    "id": "2",`, `    "v": "NULL"`, "  }", "]")
	mustLines(t, typed("insert", []any{"1", nil}, []any{"2", "NULL"}),
		"INSERT INTO `t` (`id`, `v`)", "VALUES", "  (1, NULL),", "  (2, 'NULL');")
	update := typed("update", []any{"1", "NULL"}, []any{nil, "x"})
	update.KeyColumns = []int{1}
	mustLines(t, update,
		"UPDATE `t` SET `id` = 1 WHERE `v` = 'NULL';", "UPDATE `t` SET `id` = NULL WHERE `v` = 'x';")
	mustLines(t, typed("values", []any{"1", nil}, []any{"2", "NULL"}), "'1', '2', 'NULL'")
	mustLines(t, typed("rows", []any{nil, "NULL"}), "NULL")
	mustFail(t, typed("rows", []any{nil, nil}), "No non-NULL values")

	// Without the flag the text "NULL" is SQL NULL, as before.
	legacy := typed("json", []any{"1", "NULL"})
	legacy.TypedNulls = false
	mustLines(t, legacy, "[", "  {", `    "id": "1",`, `    "v": "NULL"`, "  }", "]")
	legacy = typed("insert", []any{"1", "NULL"})
	legacy.TypedNulls = false
	mustLines(t, legacy, "INSERT INTO `t` (`id`, `v`)", "VALUES", "  (1, NULL);")
}
