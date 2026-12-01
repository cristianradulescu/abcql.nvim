// Package sqlcontext works out what the cursor is on in a SQL statement, for
// the language server: the clause it is in (and so whether a table, column,
// database or keyword is expected), the word being typed, table aliases, the
// last joined table and the identifier under a column.
//
// It is a port of the Lua module abcql.lsp.parser and keeps its behaviour:
// positions are byte offsets and the character classes are ASCII only, like
// package sqltext. Statement splitting and table names come from sqltext.
package sqlcontext

import (
	"regexp"
	"sort"
	"strings"
)

// ContextType is what completion should offer at the cursor.
type ContextType string

const (
	Database ContextType = "DATABASE"
	Table    ContextType = "TABLE"
	Column   ContextType = "COLUMN"
	Keyword  ContextType = "KEYWORD"
)

// Context is the completion context at the cursor.
type Context struct {
	Type ContextType
	// Database qualifies a table (`db.ta|`) or comes from an alias's table.
	Database string
	// Table qualifies a column (`t.co|`, or the table an alias stands for).
	Table string
	// Partial is the word being typed (backticks stripped).
	Partial string
	// ResolvedFromAlias is the alias Table was resolved from, if any.
	ResolvedFromAlias string
	// Clause is the uppercased clause keyword the cursor is in ("" for none).
	Clause string
}

// Clause is a clause keyword found before the cursor.
type Clause struct {
	Keyword string
	Context ContextType
	// Start and End are the byte range of the keyword (End exclusive).
	Start, End int
}

// clauses are the clause keywords and the completion context they open. The
// cursor's context is decided by the closest clause keyword before it, so
// comma lists (`FROM a, b|`, `SELECT x, y|`) and multi-line clauses work.
// Longer keywords come before their suffixes (LEFT JOIN before JOIN): on a
// tie the first one wins.
var clauses = []struct {
	words   []string
	context ContextType
}{
	{[]string{"SHOW", "CREATE", "TABLE"}, Table},
	{[]string{"INSERT", "INTO"}, Table},
	{[]string{"LEFT", "OUTER", "JOIN"}, Table},
	{[]string{"RIGHT", "OUTER", "JOIN"}, Table},
	{[]string{"FULL", "OUTER", "JOIN"}, Table},
	{[]string{"LEFT", "JOIN"}, Table},
	{[]string{"RIGHT", "JOIN"}, Table},
	{[]string{"INNER", "JOIN"}, Table},
	{[]string{"OUTER", "JOIN"}, Table},
	{[]string{"CROSS", "JOIN"}, Table},
	{[]string{"FULL", "JOIN"}, Table},
	{[]string{"JOIN"}, Table},
	{[]string{"FROM"}, Table},
	{[]string{"INTO"}, Table},
	{[]string{"UPDATE"}, Table},
	{[]string{"DESCRIBE"}, Table},
	{[]string{"TRUNCATE", "TABLE"}, Table},
	{[]string{"TRUNCATE"}, Table},
	{[]string{"DROP", "TABLE"}, Table},
	{[]string{"ALTER", "TABLE"}, Table},
	{[]string{"USE"}, Database},
	{[]string{"ORDER", "BY"}, Column},
	{[]string{"GROUP", "BY"}, Column},
	{[]string{"SELECT"}, Column},
	{[]string{"WHERE"}, Column},
	{[]string{"HAVING"}, Column},
	{[]string{"SET"}, Column},
	{[]string{"ON"}, Column},
	{[]string{"AND"}, Column},
	{[]string{"OR"}, Column},
	{[]string{"VALUES"}, Keyword},
	{[]string{"LIMIT"}, Keyword},
	{[]string{"OFFSET"}, Keyword},
}

// sqlKeywords are never taken for a table alias.
var sqlKeywords = map[string]bool{}

func init() {
	for _, kw := range []string{
		"WHERE", "AND", "OR", "ON", "USING", "GROUP", "ORDER", "HAVING", "LIMIT", "OFFSET", "UNION",
		"INTERSECT", "EXCEPT", "SELECT", "FROM", "JOIN", "LEFT", "RIGHT", "INNER", "OUTER", "CROSS",
		"FULL", "AS", "IN", "EXISTS", "BETWEEN", "LIKE", "IS", "NULL", "NOT", "SET", "VALUES", "INTO",
		"UPDATE", "INSERT", "DELETE", "CREATE", "ALTER", "DROP", "TABLE", "DATABASE", "INDEX", "VIEW",
	} {
		sqlKeywords[kw] = true
	}
}

// IsSQLKeyword reports whether an uppercase word is a keyword that can't be
// an alias. It is case-sensitive.
func IsSQLKeyword(word string) bool {
	return sqlKeywords[word]
}

// isSpace is Lua's %s: space, \t, \n, \v, \f, \r.
func isSpace(c byte) bool {
	return c == ' ' || (c >= '\t' && c <= '\r')
}

// isWordChar is [%w_] in the C locale.
func isWordChar(c byte) bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_'
}

// upper uppercases ASCII letters only, so byte offsets are kept.
func upper(s string) string {
	b := []byte(s)
	for i, c := range b {
		if c >= 'a' && c <= 'z' {
			b[i] = c - 'a' + 'A'
		}
	}
	return string(b)
}

// lower lowercases ASCII letters only.
func lower(s string) string {
	b := []byte(s)
	for i, c := range b {
		if c >= 'A' && c <= 'Z' {
			b[i] = c - 'A' + 'a'
		}
	}
	return string(b)
}

// Lower is the ASCII lowercase of s (what case-insensitive comparisons use).
func Lower(s string) string { return lower(s) }

// matchWords reports whether words, separated by white space, start at byte i
// of up as whole words, and returns the index after the last one.
func matchWords(up string, i int, words []string) (int, bool) {
	if i > 0 && isWordChar(up[i-1]) {
		return 0, false
	}
	j := i
	for w, word := range words {
		if w > 0 {
			k := j
			for k < len(up) && isSpace(up[k]) {
				k++
			}
			if k == j {
				return 0, false
			}
			j = k
		}
		if !strings.HasPrefix(up[j:], word) {
			return 0, false
		}
		j += len(word)
	}
	if j < len(up) && isWordChar(up[j]) {
		return 0, false
	}
	return j, true
}

// LastClause returns the clause keyword that ends closest to the end of text
// (the text before the cursor, possibly several lines), or nil.
func LastClause(text string) *Clause {
	up := upper(text)
	var best *Clause
	for _, c := range clauses {
		first := c.words[0]
		for i := 0; i+len(first) <= len(up); i++ {
			if up[i] != first[0] {
				continue
			}
			end, ok := matchWords(up, i, c.words)
			if ok && (best == nil || end > best.End) {
				best = &Clause{Keyword: strings.Join(c.words, " "), Context: c.context, Start: i, End: end}
			}
		}
	}
	return best
}

// PartialWord returns the word being typed at the end of text: its trailing
// run of [A-Za-z0-9_] (a backtick before it is not part of it).
func PartialWord(text string) string {
	i := len(text)
	for i > 0 && isWordChar(text[i-1]) {
		i--
	}
	return text[i:]
}

// IsAfterTableKeyword reports whether the closest clause before the end of
// text expects a table.
func IsAfterTableKeyword(text string) bool {
	c := LastClause(text)
	return c != nil && c.Context == Table
}

// IsAfterColumnKeyword reports whether the closest clause before the end of
// text expects a column.
func IsAfterColumnKeyword(text string) bool {
	c := LastClause(text)
	return c != nil && c.Context == Column
}

const word = `[A-Za-z0-9_]`
const space = `[ \t\n\v\f\r]`

var qualifiedRe = regexp.MustCompile("`?(" + word + "+)`?\\.`?(" + word + "*)$")

// ParseContext returns the completion context for a cursor at the 1-based
// byte column cursorCol of text (text is a line or a statement up to the
// cursor). fullQuery, the whole statement, resolves aliases; "" skips that.
func ParseContext(text string, cursorCol int, fullQuery string) Context {
	if cursorCol-1 < len(text) {
		text = text[:max(cursorCol-1, 0)]
	}
	before := text
	partial := PartialWord(before)
	clause := LastClause(before)
	keyword := ""
	if clause != nil {
		keyword = clause.Keyword
	}

	// Qualified identifier (database.table, table.column, alias.column), backticks allowed
	if m := qualifiedRe.FindStringSubmatch(before); m != nil {
		qualifier, dotPartial := m[1], m[2]
		if fullQuery != "" {
			if table, database, ok := ResolveAlias(qualifier, fullQuery); ok {
				return Context{Type: Column, Database: database, Table: table, Partial: dotPartial,
					ResolvedFromAlias: qualifier, Clause: keyword}
			}
		}
		if clause != nil && clause.Context == Table {
			return Context{Type: Table, Database: qualifier, Partial: dotPartial, Clause: keyword}
		}
		return Context{Type: Column, Table: qualifier, Partial: dotPartial, Clause: keyword}
	}

	if clause != nil && clause.Context != Keyword {
		return Context{Type: clause.Context, Partial: partial, Clause: keyword}
	}
	return Context{Type: Keyword, Partial: partial, Clause: keyword}
}

// Alias maps an alias to its table; all three are lowercase.
type Alias struct {
	Table    string
	Alias    string
	Database string
}

var aliasPatterns = []struct {
	re    *regexp.Regexp
	keywd bool // the alias may be a keyword and must then be skipped
}{
	// FROM table AS alias, FROM db.table AS alias
	{regexp.MustCompile(`FROM` + space + `+([A-Za-z0-9_.]+)` + space + `+AS` + space + `+(` + word + `+)`), false},
	// FROM table alias (without AS)
	{regexp.MustCompile(`FROM` + space + `+([A-Za-z0-9_.]+)` + space + `+(` + word + `+)` + space + `*[,;]?` + space + `*[JWGOLHS]?`), true},
	// JOIN table AS alias
	{regexp.MustCompile(`JOIN` + space + `+([A-Za-z0-9_.]+)` + space + `+AS` + space + `+(` + word + `+)`), false},
	// JOIN table alias (without AS)
	{regexp.MustCompile(`JOIN` + space + `+([A-Za-z0-9_.]+)` + space + `+(` + word + `+)` + space + `*[,;]?` + space + `*[OJWGOLHS]?`), true},
}

var dbTableRe = regexp.MustCompile("^(" + word + "+)\\.(" + word + "+)$")

// TableAliases returns the tables of a query that have an alias (`FROM t a`,
// `FROM t AS a`, `JOIN db.t a`, ...), in the order they appear, lowercased.
func TableAliases(text string) []Alias {
	type positioned struct {
		pos int
		Alias
	}
	var found []positioned
	up := upper(text)
	add := func(pos int, ref, alias string) {
		table, database := ref, ""
		if m := dbTableRe.FindStringSubmatch(ref); m != nil {
			database, table = m[1], m[2]
		}
		a := Alias{Table: lower(table), Alias: lower(alias), Database: lower(database)}
		for _, f := range found {
			if f.Alias.Alias == a.Alias && f.Table == a.Table {
				return
			}
		}
		found = append(found, positioned{pos, a})
	}
	for _, p := range aliasPatterns {
		for _, m := range p.re.FindAllStringSubmatchIndex(up, -1) {
			alias := up[m[4]:m[5]]
			if p.keywd && IsSQLKeyword(alias) {
				continue
			}
			add(m[0], up[m[2]:m[3]], alias)
		}
	}
	sort.SliceStable(found, func(i, j int) bool { return found[i].pos < found[j].pos })
	out := make([]Alias, len(found))
	for i, f := range found {
		out[i] = f.Alias
	}
	return out
}

// ResolveAlias returns the table (lowercase) and its database qualifier
// ("" when none) an alias stands for in a query; ok is false when the alias
// isn't declared there. Matching is case-insensitive.
func ResolveAlias(alias, query string) (table, database string, ok bool) {
	want := lower(alias)
	for _, a := range TableAliases(query) {
		if a.Alias == want {
			return a.Table, a.Database, true
		}
	}
	return "", "", false
}

// Joined is the table introduced by a JOIN.
type Joined struct {
	Table    string
	Database string
	// Alias is "" when the table has none; it keeps its case.
	Alias string
}

var (
	refRe     = regexp.MustCompile("^[A-Za-z0-9_.`]+")
	asAliasRe = regexp.MustCompile("^" + space + "+[Aa][Ss]" + space + "+`?(" + word + "+)`?")
	aliasRe   = regexp.MustCompile("^" + space + "+`?(" + word + "+)`?")
)

// LastJoinedTable returns the table of the last `JOIN ` before the end of
// text, with its alias, or nil when there is none.
func LastJoinedTable(text string) *Joined {
	up := upper(text)
	last := -1
	for i := 0; i+4 <= len(up); i++ {
		if end, ok := matchWords(up, i, []string{"JOIN"}); ok && end < len(up) && isSpace(up[end]) {
			for end < len(up) && isSpace(up[end]) {
				end++
			}
			last = end
		}
	}
	if last < 0 {
		return nil
	}
	ref := refRe.FindString(text[last:])
	if ref == "" {
		return nil
	}
	rest := text[last+len(ref):]
	alias := ""
	if m := asAliasRe.FindStringSubmatch(rest); m != nil {
		alias = m[1]
	} else if m := aliasRe.FindStringSubmatch(rest); m != nil {
		alias = m[1]
	}
	if alias != "" && IsSQLKeyword(upper(alias)) {
		alias = ""
	}
	clean := strings.ReplaceAll(ref, "`", "")
	if m := dbTableRe.FindStringSubmatch(clean); m != nil {
		return &Joined{Table: m[2], Database: m[1], Alias: alias}
	}
	return &Joined{Table: clean, Alias: alias}
}

// Identifier is the identifier under a column of a line.
type Identifier struct {
	Name      string
	Qualifier string
	// StartCol and EndCol are the 0-based byte range of the whole word,
	// qualifier and backticks included (EndCol exclusive).
	StartCol, EndCol int
}

func isIdentChar(c byte) bool {
	return isWordChar(c) || c == '.' || c == '`'
}

var plainIdentRe = regexp.MustCompile("^(" + word + "+)\\.?$")

// IdentifierAt returns the identifier (`name` or `qualifier.name`) under the
// 0-based byte column col of line, or nil.
func IdentifierAt(line string, col int) *Identifier {
	if col < 0 || col >= len(line) || !isIdentChar(line[col]) {
		return nil
	}
	s := col
	for s > 0 && isIdentChar(line[s-1]) {
		s--
	}
	e := col
	for e < len(line) && isIdentChar(line[e]) {
		e++
	}
	w := strings.ReplaceAll(line[s:e], "`", "")
	if w == "" {
		return nil
	}
	if m := dbTableRe.FindStringSubmatch(w); m != nil {
		return &Identifier{Name: m[2], Qualifier: m[1], StartCol: s, EndCol: e}
	}
	if m := plainIdentRe.FindStringSubmatch(w); m != nil {
		return &Identifier{Name: m[1], StartCol: s, EndCol: e}
	}
	return nil
}
