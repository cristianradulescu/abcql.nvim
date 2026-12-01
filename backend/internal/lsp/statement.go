package lsp

import (
	"fmt"
	"sort"
	"strings"

	"github.com/cristianradulescu/abcql-backend/internal/sqlcontext"
	"github.com/cristianradulescu/abcql-backend/internal/sqltext"
)

// stmtContext is the statement under a cursor.
type stmtContext struct {
	// text is the whole statement (or the cursor's line outside any).
	text string
	// before is the statement's text up to the cursor.
	before string
	// startLine and endLine are 1-indexed.
	startLine, endLine int
	stmt               *sqltext.Statement
}

// statementAt returns the statement under the 0-based line row and byte
// column col, with its text before the cursor: on a line shared by several
// statements, the last one starting at or before the cursor. Outside any
// statement it is the line.
func (d *document) statementAt(row, col int) stmtContext {
	line := d.line(row)
	col = max(min(col, len(line)), 0)
	var st *sqltext.Statement
	for i := range d.stmts {
		cand := &d.stmts[i]
		if row+1 < cand.StartLine || row+1 > cand.EndLine {
			continue
		}
		// Past the statement's semicolon on its last line
		if endRow, endCol := textPosition(cand, len(cand.Text)); endRow == row && endCol < col &&
			strings.Contains(line[endCol:col], ";") {
			continue
		}
		if st == nil || cand.StartLine < row+1 || cand.StartCol <= col {
			st = cand
		}
	}
	if st != nil {
		var b strings.Builder
		for l := st.StartLine - 1; l < row; l++ {
			text := d.line(l)
			if l == st.StartLine-1 {
				text = text[min(st.StartCol, len(text)):]
			}
			b.WriteString(text)
			b.WriteByte('\n')
		}
		if row == st.StartLine-1 {
			b.WriteString(line[min(st.StartCol, col):col])
		} else {
			b.WriteString(line[:col])
		}
		return stmtContext{text: st.Text, before: b.String(), startLine: st.StartLine, endLine: st.EndLine, stmt: st}
	}
	// Outside any statement: the line from its last semicolon before the cursor
	start := 0
	for i := 0; i < col; {
		if stop, ok := sqltext.SkipLiteral(line[:col], i); ok {
			i = stop
			continue
		}
		if line[i] == ';' {
			start = i + 1
		}
		i++
	}
	return stmtContext{text: line[start:], before: line[start:col], startLine: row + 1, endLine: row + 1}
}

// textPosition maps a byte offset into stmt.Text to a 0-based line and byte
// column in the document.
func textPosition(stmt *sqltext.Statement, offset int) (int, int) {
	before := stmt.Text[:min(offset, len(stmt.Text))]
	newlines := strings.Count(before, "\n")
	col := len(before) - (strings.LastIndexByte(before, '\n') + 1)
	if newlines == 0 {
		col += stmt.StartCol
	}
	return stmt.StartLine - 1 + newlines, col
}

// tableRef is a table of the cache used in a statement, with the name the
// statement refers to it by (its alias, else its name).
type tableRef struct {
	database, name, ref string
}

// knownTables are a statement's tables that exist in the cache.
func knownTables(cache *Cache, text string) []tableRef {
	var found []tableRef
	for _, name := range sqltext.TableNames(text) {
		if db, real, ok := cache.FindTable(name, ""); ok {
			found = append(found, tableRef{database: db, name: real, ref: real})
		}
	}
	return found
}

// statementTables are knownTables with their aliases.
func statementTables(cache *Cache, text string) []tableRef {
	aliases := map[string]string{}
	for _, a := range sqlcontext.TableAliases(text) {
		if _, ok := aliases[a.Table]; !ok {
			aliases[a.Table] = a.Alias
		}
	}
	tables := knownTables(cache, text)
	for i := range tables {
		if alias, ok := aliases[sqlcontext.Lower(tables[i].name)]; ok {
			tables[i].ref = alias
		}
	}
	return tables
}

// joinCondition is a suggested ON condition.
type joinCondition struct {
	text   string
	viaFK  bool
	detail string
}

// renderCondition renders `a.x = b.x AND a.y = b.y`.
func renderCondition(leftRef string, leftCols []string, rightRef string, rightCols []string) string {
	parts := make([]string, len(leftCols))
	for i := range leftCols {
		parts[i] = fmt.Sprintf("%s.%s = %s.%s", leftRef, leftCols[i], rightRef, rightCols[i])
	}
	return strings.Join(parts, " AND ")
}

// joinConditions are the conditions joining a and b: foreign keys in either
// direction (composite keys whole), then columns sharing name and type.
func joinConditions(cache *Cache, a, b tableRef) []joinCondition {
	var conds []joinCondition
	used := map[string]bool{}
	lowerB, lowerA := sqlcontext.Lower(b.name), sqlcontext.Lower(a.name)

	for _, fk := range cache.foreignKeys(a.database, a.name) {
		if sqlcontext.Lower(fk.refTable) == lowerB {
			conds = append(conds, joinCondition{
				text:   renderCondition(a.ref, fk.columns, b.ref, fk.refColumns),
				viaFK:  true,
				detail: fmt.Sprintf("FK %s → %s", a.name, b.name),
			})
			for _, c := range fk.columns {
				used[sqlcontext.Lower(c)] = true
			}
		}
	}
	for _, fk := range cache.foreignKeys(b.database, b.name) {
		if sqlcontext.Lower(fk.refTable) == lowerA {
			conds = append(conds, joinCondition{
				text:   renderCondition(a.ref, fk.refColumns, b.ref, fk.columns),
				viaFK:  true,
				detail: fmt.Sprintf("FK %s → %s", b.name, a.name),
			})
			for _, c := range fk.refColumns {
				used[sqlcontext.Lower(c)] = true
			}
		}
	}

	bCols := map[string]int{}
	bColumns := cache.Columns(b.database, b.name)
	for i, c := range bColumns {
		bCols[sqlcontext.Lower(c.Name)] = i
	}
	for _, c := range cache.Columns(a.database, a.name) {
		key := sqlcontext.Lower(c.Name)
		i, ok := bCols[key]
		if ok && bColumns[i].Type == c.Type && !used[key] {
			conds = append(conds, joinCondition{
				text:   renderCondition(a.ref, []string{c.Name}, b.ref, []string{bColumns[i].Name}),
				detail: fmt.Sprintf("same column in %s and %s", a.name, b.name),
			})
		}
	}
	return conds
}

// joinConditionsAt are the conditions to offer after ON: between the last
// joined table and every other table of the statement.
func joinConditionsAt(cache *Cache, text, before string) []joinCondition {
	joined := sqlcontext.LastJoinedTable(before)
	if joined == nil {
		return nil
	}
	db, real, ok := cache.FindTable(joined.Table, joined.Database)
	if !ok {
		return nil
	}
	ref := joined.Alias
	if ref == "" {
		ref = real
	}
	joinedRef := tableRef{database: db, name: real, ref: ref}
	var conds []joinCondition
	for _, other := range statementTables(cache, text) {
		if sqlcontext.Lower(other.name) != sqlcontext.Lower(real) {
			conds = append(conds, joinConditions(cache, joinedRef, other)...)
		}
	}
	return conds
}

// suggestAlias makes a short alias from a table's initials that isn't taken
// (lowercase names in use): employees_dept -> ed, ed2, ...
func suggestAlias(table string, taken map[string]bool) string {
	var initials strings.Builder
	inRun := false
	for i := 0; i < len(table); i++ {
		c := table[i]
		alnum := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
		if alnum && !inRun {
			initials.WriteString(sqlcontext.Lower(string(c)))
		}
		inRun = alnum
	}
	base := initials.String()
	if base == "" {
		base = "t"
	}
	alias := base
	for n := 2; taken[alias]; n++ {
		alias = base + itoa(n)
	}
	return alias
}

// joinSuggestion is a `JOIN table alias ON condition` suggestion.
type joinSuggestion struct {
	table, alias, condition, detail string
}

// joinTableSuggestions are the tables linked by a foreign key to a table of
// the statement, sorted by table name.
func joinTableSuggestions(cache *Cache, text string) []joinSuggestion {
	present := statementTables(cache, text)
	if len(present) == 0 {
		return nil
	}
	taken := map[string]bool{}
	for _, t := range present {
		taken[sqlcontext.Lower(t.ref)] = true
		taken[sqlcontext.Lower(t.name)] = true
	}
	var out []joinSuggestion
	seen := map[string]bool{}
	for _, db := range cache.Databases() {
		for _, candidate := range cache.Tables(db) {
			if taken[sqlcontext.Lower(candidate)] {
				continue
			}
			alias := suggestAlias(candidate, taken)
			cand := tableRef{database: db, name: candidate, ref: alias}
			for _, existing := range present {
				for _, cond := range joinConditions(cache, cand, existing) {
					key := sqlcontext.Lower(candidate) + "|" + cond.text
					if cond.viaFK && !seen[key] {
						seen[key] = true
						out = append(out, joinSuggestion{table: candidate, alias: alias, condition: cond.text, detail: cond.detail})
					}
				}
			}
		}
	}
	sort.SliceStable(out, func(i, j int) bool { return out[i].table < out[j].table })
	return out
}
