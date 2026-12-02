// Package export formats query results for the clipboard or a file: csv,
// tsv, json, values, rows, markdown, insert and update. It is a port of the
// former Lua formatters (abcql.export.*); the export flow (pickers, scope,
// file name, clipboard) stays in Lua.
//
// Cells are strings, and a missing or null cell (JSON null) is SQL NULL:
// skipped by values and rows, NULL in insert, update and markdown, null in
// json, and an empty field in csv/tsv. Unless the request has typed_nulls,
// the text "NULL" (how abcql-backend exec writes a NULL cell) is SQL NULL
// too, and csv/tsv print it as is. With typed_nulls (abcql.nvim sends it,
// having turned the NULLs exec listed into nulls) the text "NULL" is a
// value like any other, and a null cell is NULL in csv/tsv as before.
package export

import (
	"fmt"
	"sort"
	"strconv"
	"strings"

	"github.com/cristianradulescu/abcql-backend/internal/dialect"
)

// Request is what to format.
type Request struct {
	Format  string   `json:"format"`
	Headers []string `json:"headers"`
	// Rows hold strings; null (or a missing trailing cell) is no value.
	Rows [][]any `json:"rows"`
	// Engine picks identifier and string quoting for insert/update; ""
	// leaves identifiers bare (the result has no datasource).
	Engine string `json:"engine"`
	// Table is the table insert/update write to; "" gives Placeholder.
	Table string `json:"table"`
	// KeyColumns are the 0-based columns update matches rows on.
	KeyColumns []int `json:"key_columns"`
	// TypedNulls says only null cells are SQL NULL; without it the text
	// "NULL" is one too.
	TypedNulls bool `json:"typed_nulls"`
}

// Result is the formatted output.
type Result struct {
	Lines     []string `json:"lines"`
	Extension string   `json:"extension"`
	// Charwise output pastes inline (values is one line for `IN (...)`).
	Charwise bool `json:"charwise"`
}

// Format describes one export format.
type Format struct {
	Name        string `json:"name"`
	Description string `json:"description"`
	Extension   string `json:"extension"`
	Charwise    bool   `json:"charwise"`
	format      func(*Request) ([]string, error)
}

// Placeholder is the table insert/update write to when the query's table
// isn't known (a join, a history entry without one).
const Placeholder = "<table>"

var formats = []Format{
	{Name: "csv", Description: "comma-separated table, RFC 4180 quoting", Extension: "csv", format: csv},
	{Name: "insert", Description: "INSERT INTO statement (<table> placeholder if unclear)", Extension: "sql", format: insert},
	{Name: "json", Description: "array of objects", Extension: "json", format: jsonLines},
	{Name: "markdown", Description: "GitHub-style pipe table", Extension: "md", format: markdown},
	{Name: "rows", Description: "one value per line", Extension: "rows", format: rows},
	{Name: "tsv", Description: "tab-separated table", Extension: "tsv", format: tsv},
	{Name: "update", Description: "UPDATE per row, you pick the WHERE column", Extension: "sql", format: update},
	{Name: "values", Description: "one comma-separated line for IN (...)", Extension: "values", Charwise: true, format: values},
}

// Formats lists the formats, sorted by name.
func Formats() []Format {
	out := append([]Format{}, formats...)
	sort.Slice(out, func(i, j int) bool { return out[i].Name < out[j].Name })
	return out
}

// Export formats a request.
func Export(req *Request) (*Result, error) {
	var f *Format
	names := make([]string, 0, len(formats))
	for i := range formats {
		names = append(names, formats[i].Name)
		if formats[i].Name == req.Format {
			f = &formats[i]
		}
	}
	if f == nil {
		sort.Strings(names)
		return nil, fmt.Errorf("Unknown export format '%s'. Available formats: %s", req.Format, strings.Join(names, ", "))
	}
	if req.Headers == nil {
		return nil, fmt.Errorf("Results missing headers")
	}
	if req.Rows == nil {
		return nil, fmt.Errorf("Results missing rows")
	}
	lines, err := f.format(req)
	if err != nil {
		return nil, err
	}
	return &Result{Lines: lines, Extension: f.Extension, Charwise: f.Charwise}, nil
}

// cell returns a cell's text; ok is false when it is missing or null.
func cell(row []any, i int) (string, bool) {
	if i < 0 || i >= len(row) || row[i] == nil {
		return "", false
	}
	switch v := row[i].(type) {
	case string:
		return v, true
	case float64:
		return strconv.FormatFloat(v, 'f', -1, 64), true
	case bool:
		return strconv.FormatBool(v), true
	}
	return fmt.Sprint(row[i]), true
}

// sqlValue returns a cell's text, ok false for SQL NULL (null, missing, or
// the text "NULL" unless typed).
func sqlValue(row []any, i int, typed bool) (string, bool) {
	s, ok := cell(row, i)
	if !ok || (!typed && s == "NULL") {
		return "", false
	}
	return s, true
}

// table formats the header row and every row with one function per field.
func table(req *Request, field func(string) string, sep string) []string {
	n := len(req.Headers)
	line := func(get func(int) string) string {
		fields := make([]string, n)
		for i := range fields {
			fields[i] = field(get(i))
		}
		return strings.Join(fields, sep)
	}
	lines := []string{line(func(i int) string { return req.Headers[i] })}
	for _, row := range req.Rows {
		lines = append(lines, line(func(i int) string {
			s, ok := cell(row, i)
			if !ok && req.TypedNulls {
				return "NULL"
			}
			return s
		}))
	}
	return lines
}

// csv quotes a field (RFC 4180) when it holds a comma, a double quote or a
// line break, doubling its double quotes.
func csv(req *Request) ([]string, error) {
	return table(req, func(s string) string {
		if strings.ContainsAny(s, ",\"\n\r") {
			return `"` + strings.ReplaceAll(s, `"`, `""`) + `"`
		}
		return s
	}, ","), nil
}

// tsv replaces tabs and line breaks in a field with spaces.
func tsv(req *Request) ([]string, error) {
	return table(req, func(s string) string {
		return strings.NewReplacer("\t", " ", "\n", " ", "\r", " ").Replace(s)
	}, "\t"), nil
}

// markdownCell escapes backslashes and pipes and turns line breaks into <br>.
func markdownCell(row []any, i int) string {
	s, ok := cell(row, i)
	if !ok {
		return "NULL"
	}
	s = strings.NewReplacer(`\`, `\\`, "|", `\|`, "\r\n", "<br>", "\n", "<br>", "\r", "<br>").Replace(s)
	return s
}

// markdown is a GitHub-flavored pipe table, columns padded to their display
// width (at least 3, the divider's minimum).
func markdown(req *Request) ([]string, error) {
	n := len(req.Headers)
	header := make([]string, n)
	widths := make([]int, n)
	for i, h := range req.Headers {
		header[i] = markdownCell([]any{h}, 0)
		widths[i] = max(3, DisplayWidth(header[i]))
	}
	body := make([][]string, len(req.Rows))
	for r, row := range req.Rows {
		cells := make([]string, n)
		for i := range cells {
			cells[i] = markdownCell(row, i)
			widths[i] = max(widths[i], DisplayWidth(cells[i]))
		}
		body[r] = cells
	}
	format := func(cells []string) string {
		out := make([]string, n)
		for i, c := range cells {
			out[i] = c + strings.Repeat(" ", widths[i]-DisplayWidth(c))
		}
		return "| " + strings.Join(out, " | ") + " |"
	}
	divider := make([]string, n)
	for i := range divider {
		divider[i] = strings.Repeat("-", widths[i])
	}
	lines := []string{format(header), "| " + strings.Join(divider, " | ") + " |"}
	for _, cells := range body {
		lines = append(lines, format(cells))
	}
	return lines, nil
}

// nonNull lists every non-NULL value, row by row.
func nonNull(req *Request) []string {
	var out []string
	for _, row := range req.Rows {
		for i := range req.Headers {
			if s, ok := sqlValue(row, i, req.TypedNulls); ok {
				out = append(out, s)
			}
		}
	}
	return out
}

// rows puts every non-NULL value on its own line, each run of line breaks
// inside a value replaced by one space.
func rows(req *Request) ([]string, error) {
	vals := nonNull(req)
	if len(vals) == 0 {
		return nil, fmt.Errorf("No non-NULL values")
	}
	for i, v := range vals {
		vals[i] = lineBreaks.ReplaceAllString(v, " ")
	}
	return vals, nil
}

// IsNumber reports whether a value is safe as an unquoted SQL number: an
// optional minus, digits without a leading zero (or a single 0), and an
// optional fraction. "007" stays a string.
func IsNumber(s string) bool {
	return numberRe.MatchString(s) || (zeroRe.MatchString(s) && !leadingZeroRe.MatchString(s))
}

// values is one comma-separated line for `IN (...)`: NULLs skipped, numbers
// bare when every value is one, otherwise every value quoted for the engine
// like insert's strings.
func values(req *Request) ([]string, error) {
	vals := nonNull(req)
	if len(vals) == 0 {
		return nil, fmt.Errorf("No non-NULL values")
	}
	numeric := true
	for _, v := range vals {
		numeric = numeric && IsNumber(v)
	}
	if !numeric {
		q, err := quotingFor(req)
		if err != nil {
			return nil, err
		}
		for i, v := range vals {
			vals[i] = q.quote(v)
		}
	}
	return []string{strings.Join(vals, ", ")}, nil
}

// quoting is how insert/update quote names and strings for an engine.
type quoting struct {
	d     dialect.Dialect // nil: bare identifiers, MySQL string quoting
	typed bool            // the request's TypedNulls
}

func quotingFor(req *Request) (quoting, error) {
	if req.Engine == "" {
		return quoting{typed: req.TypedNulls}, nil
	}
	d, err := dialect.For(req.Engine)
	if err != nil {
		return quoting{}, err
	}
	return quoting{d: d, typed: req.TypedNulls}, nil
}

func (q quoting) ident(name string) string {
	if q.d == nil {
		return name
	}
	return q.d.QuoteIdent(name)
}

// literal is a cell as SQL: NULL, a bare number or BLOB hex (0xCAFE), else
// a quoted string.
func (q quoting) literal(row []any, i int) string {
	s, ok := sqlValue(row, i, q.typed)
	if !ok {
		return "NULL"
	}
	if IsNumber(s) || hexRe.MatchString(s) {
		return s
	}
	return q.quote(s)
}

// quote quotes a string for the engine; without one, the MySQL way (it
// can't end the literal in either engine, though SQLite reads a doubled
// backslash as two).
func (q quoting) quote(s string) string {
	if q.d == nil {
		return dialect.MySQL{}.QuoteString(s)
	}
	return q.d.QuoteString(s)
}

func (q quoting) target(table string) string {
	if table == "" {
		return Placeholder
	}
	return q.ident(table)
}

// insert is one multi-row INSERT INTO ... VALUES ...; statement, columns
// named after the headers.
func insert(req *Request) ([]string, error) {
	if len(req.Rows) == 0 {
		return nil, fmt.Errorf("No rows to insert")
	}
	q, err := quotingFor(req)
	if err != nil {
		return nil, err
	}
	columns := make([]string, len(req.Headers))
	for i, h := range req.Headers {
		columns[i] = q.ident(h)
	}
	lines := []string{fmt.Sprintf("INSERT INTO %s (%s)", q.target(req.Table), strings.Join(columns, ", ")), "VALUES"}
	for r, row := range req.Rows {
		cells := make([]string, len(req.Headers))
		for i := range cells {
			cells[i] = q.literal(row, i)
		}
		end := ","
		if r == len(req.Rows)-1 {
			end = ";"
		}
		lines = append(lines, "  ("+strings.Join(cells, ", ")+")"+end)
	}
	return lines, nil
}

// update is one UPDATE ... SET ... WHERE ...; per row. The key columns form
// the WHERE condition (joined with AND, a NULL key as IS NULL) and are left
// out of SET.
func update(req *Request) ([]string, error) {
	isKey := map[int]bool{}
	var keys []int
	for _, k := range req.KeyColumns {
		if k < 0 || k >= len(req.Headers) {
			return nil, fmt.Errorf("No WHERE column selected")
		}
		if !isKey[k] {
			isKey[k] = true
			keys = append(keys, k)
		}
	}
	if len(keys) == 0 {
		return nil, fmt.Errorf("No WHERE column selected")
	}
	if len(keys) >= len(req.Headers) {
		return nil, fmt.Errorf("Nothing to update besides the WHERE columns")
	}
	if len(req.Rows) == 0 {
		return nil, fmt.Errorf("No rows to update")
	}
	q, err := quotingFor(req)
	if err != nil {
		return nil, err
	}
	target := q.target(req.Table)
	var lines []string
	for _, row := range req.Rows {
		var sets, conds []string
		for i, h := range req.Headers {
			if !isKey[i] {
				sets = append(sets, q.ident(h)+" = "+q.literal(row, i))
			}
		}
		for _, k := range keys {
			name, value := q.ident(req.Headers[k]), q.literal(row, k)
			if value == "NULL" {
				conds = append(conds, name+" IS NULL")
			} else {
				conds = append(conds, name+" = "+value)
			}
		}
		lines = append(lines, fmt.Sprintf("UPDATE %s SET %s WHERE %s;", target, strings.Join(sets, ", "), strings.Join(conds, " AND ")))
	}
	return lines, nil
}
