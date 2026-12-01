package sqltext

import (
	"fmt"
	"strings"
)

type tokenKind int

const (
	tokWord tokenKind = iota
	tokQuoted
	tokPunct
)

// token is a top-level token of a statement.
type token struct {
	kind  tokenKind
	value string // uppercased for words, raw otherwise
	raw   string
	pos   int // 1-indexed byte offset in the statement
}

// isIdentChar is [%w_$].
func isIdentChar(c byte) bool {
	return isWordChar(c) || c == '$'
}

// topLevelTokens returns the tokens outside any parentheses, so subqueries
// and CTE bodies are skipped (an opening `(` is kept as a token). Comments
// are dropped.
func topLevelTokens(sql string) []token {
	var tokens []token
	depth := 0
	i := 0
	for i < len(sql) {
		c := sql[i]
		if after, ok := SkipLiteral(sql, i); ok {
			if depth == 0 && (c == '\'' || c == '"' || c == '`') {
				raw := sql[i:after]
				tokens = append(tokens, token{kind: tokQuoted, value: raw, raw: raw, pos: i + 1})
			}
			i = after
		} else if isIdentChar(c) {
			j := i
			for j < len(sql) && isIdentChar(sql[j]) {
				j++
			}
			word := sql[i:j]
			if depth == 0 {
				tokens = append(tokens, token{kind: tokWord, value: upper(word), raw: word, pos: i + 1})
			}
			i = j
		} else {
			if depth == 0 && !isSpace(c) {
				punct := sql[i : i+1]
				tokens = append(tokens, token{kind: tokPunct, value: punct, raw: punct, pos: i + 1})
			}
			if c == '(' {
				depth++
			} else if c == ')' && depth > 0 {
				depth--
			}
			i++
		}
	}
	return tokens
}

// tokenAt returns the j-th token, or nil past the end.
func tokenAt(tokens []token, j int) *token {
	if j < 0 || j >= len(tokens) {
		return nil
	}
	return &tokens[j]
}

// tableNameAt returns the possibly qualified table name starting at token j
// (for example db.`orders`), or "".
func tableNameAt(tokens []token, j int) string {
	isName := func(t *token) bool { return t != nil && t.kind != tokPunct }
	if !isName(tokenAt(tokens, j)) {
		return ""
	}
	name := tokens[j].raw
	for {
		dot, next := tokenAt(tokens, j+1), tokenAt(tokens, j+2)
		if dot == nil || dot.value != "." || !isName(next) {
			return name
		}
		name += "." + next.raw
		j += 2
	}
}

// dmlKeywords start the main statement after a WITH clause.
var dmlKeywords = setOf("SELECT", "INSERT", "REPLACE", "UPDATE", "DELETE", "TABLE", "VALUES")

// afterWhere are clauses that may follow the WHERE condition of an UPDATE/DELETE.
var afterWhere = setOf("ORDER", "LIMIT", "RETURNING")

// trivialWhere are always-true conditions (tokens concatenated, uppercased).
var trivialWhere = setOf("1", "1=1", "TRUE")

// nonRestrictingJoins don't restrict the rows of the left-hand table.
var nonRestrictingJoins = setOf("LEFT", "RIGHT", "OUTER", "CROSS", "NATURAL")

// hasInnerJoin reports whether tokens[from:stop] contain an inner join (JOIN,
// INNER JOIN, STRAIGHT_JOIN) with an ON/USING condition.
func hasInnerJoin(tokens []token, from, stop int) bool {
	for k := from; k < stop; k++ {
		v := tokens[k].value
		if v != "JOIN" && v != "STRAIGHT_JOIN" {
			continue
		}
		if prev := tokenAt(tokens, k-1); prev != nil && nonRestrictingJoins[prev.value] {
			continue
		}
		for m := k + 1; m < stop; m++ {
			switch tokens[m].value {
			case "ON", "USING":
				return true
			case "JOIN", "STRAIGHT_JOIN":
				m = stop
			}
		}
	}
	return false
}

// Danger describes a statement that affects every row of a table.
type Danger struct {
	// Keyword is UPDATE, DELETE or TRUNCATE.
	Keyword string `json:"keyword"`
	// Table is the target table, when it could be determined.
	Table string `json:"table,omitempty"`
	// Pos is the 1-indexed byte offset of the keyword in the statement.
	Pos int `json:"pos"`
	// Message explains it, for example "DELETE without WHERE affects every row in t".
	Message string `json:"message"`
}

func isAllDigits(s string) bool {
	if s == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		if !isDigit(s[i]) {
			return false
		}
	}
	return true
}

// Dangerous detects a statement that affects every row of a table: UPDATE or
// DELETE with no top-level WHERE (or a literal WHERE 1, 1=1 or TRUE), and
// TRUNCATE. WHEREs inside subqueries, CTE bodies, strings or comments don't
// count, and an inner join with ON/USING counts as a restriction. Returns nil
// when unsure.
func Dangerous(sql string) *Danger {
	tokens := topLevelTokens(sql)
	if len(tokens) == 0 || tokens[0].kind != tokWord {
		return nil
	}
	first := tokens[0]

	result := func(keyword, table string, pos int, what, rows string) *Danger {
		if rows == "" {
			rows = "every row"
		}
		msg := what + " " + rows
		if table != "" {
			msg += " in " + table
		}
		return &Danger{Keyword: keyword, Table: table, Pos: pos, Message: msg}
	}

	if first.value == "TRUNCATE" {
		j := 1
		if t := tokenAt(tokens, 1); t != nil && t.value == "TABLE" {
			j = 2
		}
		return result("TRUNCATE", tableNameAt(tokens, j), first.pos, "TRUNCATE removes", "")
	}

	i := 0
	if first.value == "WITH" {
		for i < len(tokens) && !(tokens[i].kind == tokWord && dmlKeywords[tokens[i].value]) {
			i++
		}
	}
	if i >= len(tokens) {
		return nil
	}
	keyword := tokens[i].value
	if keyword != "UPDATE" && keyword != "DELETE" {
		return nil
	}

	table := ""
	where, set, limit := -1, -1, -1
	ordered := false
	for k := i + 1; k < len(tokens); k++ {
		t := tokens[k]
		if t.kind != tokWord {
			continue
		}
		switch {
		case t.value == "WHERE" && where < 0:
			where = k
		case t.value == "SET" && set < 0:
			set = k
		case t.value == "ORDER":
			ordered = true
		case t.value == "LIMIT":
			limit = k
		case keyword == "DELETE" && t.value == "FROM" && table == "":
			table = tableNameAt(tokens, k+1)
		}
	}

	// An inner join already restricts the rows of the target table.
	stop := len(tokens)
	for _, k := range []int{set, where, limit} {
		if k >= 0 {
			stop = k
			break
		}
	}
	if hasInnerJoin(tokens, i+1, stop) {
		return nil
	}
	if keyword == "UPDATE" {
		j := i + 1
		for j < len(tokens) && (tokens[j].value == "LOW_PRIORITY" || tokens[j].value == "IGNORE") {
			j++
		}
		if j < len(tokens) && tokens[j].value == "OR" { // SQLite: UPDATE OR REPLACE t
			j += 2
		}
		table = tableNameAt(tokens, j)
	}

	rows := ""
	if limit >= 0 {
		count, after := tokenAt(tokens, limit+1), tokenAt(tokens, limit+2)
		if count != nil && isAllDigits(count.value) && after == nil {
			arbitrary := " arbitrary"
			if ordered {
				arbitrary = ""
			}
			rows = fmt.Sprintf("up to %s%s rows", count.value, arbitrary)
		} else {
			rows = "arbitrary rows (LIMIT)"
		}
	}

	if where < 0 {
		return result(keyword, table, tokens[i].pos, keyword+" without WHERE affects", rows)
	}
	var cond strings.Builder
	for k := where + 1; k < len(tokens); k++ {
		if tokens[k].kind == tokWord && afterWhere[tokens[k].value] {
			break
		}
		cond.WriteString(tokens[k].value)
	}
	if condition := cond.String(); trivialWhere[condition] {
		return result(keyword, table, tokens[i].pos, fmt.Sprintf("%s with WHERE %s affects", keyword, condition), rows)
	}
	return nil
}

// FirstDangerous returns the first dangerous statement among those sql splits
// into (sql may hold several), or nil.
func FirstDangerous(sql string) *Danger {
	for _, stmt := range Scan(sql) {
		if d := Dangerous(stmt.Text); d != nil {
			return d
		}
	}
	return nil
}
