package sqltext

import "fmt"

// Auto-LIMIT: add `LIMIT n` to a plain top-level SELECT before it is sent, so
// the server limits the result instead of the backend's max_rows cap.
//
// The rule is deliberately conservative. Only a statement starting with
// SELECT, or WITH whose main statement is a SELECT, is considered (a UNION of
// SELECTs counts). Words inside strings, backtick identifiers, comments and
// parentheses (subqueries, derived tables, CTE bodies, parenthesised UNION
// branches) are ignored. A statement with its own top-level LIMIT is left as
// written. SELECT ... INTO, several statements, unbalanced parentheses or
// anything else unusual is left alone, and max_rows still applies to it.

// Limit statuses.
const (
	// LimitAdded means a LIMIT was added to the statement.
	LimitAdded = "added"
	// LimitExplicit means the statement has its own top-level LIMIT.
	LimitExplicit = "explicit"
)

// limitToken is a word (uppercased) or one of ( ) ; , with its byte range
// [start, end), parenthesis depth, and where the SQL before it ends
// (ignoring white space and comments).
type limitToken struct {
	word   string
	start  int
	end    int
	depth  int
	before int
}

// tokenizeLimit returns the tokens of a statement (nil when parentheses don't
// balance) and the end of the last character that isn't white space or a
// comment. Strings, identifiers, comments, numbers, variables and words
// qualified by a `.` produce no token.
func tokenizeLimit(sql string) ([]limitToken, int) {
	tokens := []limitToken{}
	n := len(sql)
	depth := 0
	lastEnd := 0
	i := 0
	for i < n {
		c := sql[i]
		if skipped, ok := SkipLiteral(sql, i); ok {
			if c == '\'' || c == '"' || c == '`' {
				lastEnd = skipped
			}
			i = skipped
		} else if isSpace(c) {
			i++
		} else if isAlpha(c) || c == '_' {
			j := i
			for j < n && isIdentChar(sql[j]) {
				j++
			}
			if i == 0 || sql[i-1] != '.' {
				tokens = append(tokens, limitToken{word: upper(sql[i:j]), start: i, end: j, depth: depth, before: lastEnd})
			}
			i = j
			lastEnd = i
		} else if c == '@' || isDigit(c) {
			for i < n && (isIdentChar(sql[i]) || sql[i] == '@' || sql[i] == '.') {
				i++
			}
			lastEnd = i
		} else if c == '(' || c == ')' || c == ';' || c == ',' {
			if c == ')' {
				depth--
				if depth < 0 {
					return nil, lastEnd
				}
			}
			tokens = append(tokens, limitToken{word: string(c), start: i, end: i + 1, depth: depth, before: lastEnd})
			if c == '(' {
				depth++
			}
			lastEnd = i + 1
			i++
		} else {
			lastEnd = i + 1
			i++
		}
	}
	if depth != 0 {
		return nil, lastEnd
	}
	return tokens, lastEnd
}

// withTargets are main statement keywords that may follow a WITH clause.
var withTargets = setOf("SELECT", "INSERT", "UPDATE", "DELETE", "REPLACE", "VALUES")

type limitKind int

const (
	limitOther limitKind = iota
	limitPlain
	limitHasOwn
)

// analyseLimit classifies a statement's top level and, for a plain SELECT,
// returns the byte index where a LIMIT goes.
func analyseLimit(sql string) (limitKind, int) {
	tokens, lastEnd := tokenizeLimit(sql)
	if len(tokens) == 0 {
		return limitOther, 0
	}

	// Ignore one trailing `;`; anything after a top-level `;` is another statement.
	last := len(tokens) - 1
	if tokens[last].word == ";" {
		if lastEnd != tokens[last].end {
			return limitOther, 0
		}
		lastEnd = tokens[last].before
		last--
	}
	for k := 0; k <= last; k++ {
		if tokens[k].word == ";" {
			return limitOther, 0
		}
	}
	if last < 0 {
		return limitOther, 0
	}

	// `(SELECT ... LIMIT n)`: the wrapped query's own LIMIT counts, but no
	// LIMIT is added (SQLite doesn't accept a parenthesised query).
	if tokens[0].word == "(" {
		closing := -1
		for k := 1; k <= last; k++ {
			if tokens[k].word == ")" && tokens[k].depth == 0 {
				closing = k
				break
			}
		}
		if closing == last {
			if inner, _ := analyseLimit(sql[tokens[0].end:tokens[last].start]); inner == limitHasOwn {
				return limitHasOwn, 0
			}
		}
		return limitOther, 0
	}

	switch tokens[0].word {
	case "WITH":
		for k := 1; k <= last; k++ {
			if word := tokens[k].word; tokens[k].depth == 0 && withTargets[word] {
				if word != "SELECT" {
					return limitOther, 0
				}
				break
			}
		}
	case "SELECT":
	default:
		return limitOther, 0
	}

	wordAt := func(k int) string {
		if k <= last {
			return tokens[k].word
		}
		return ""
	}

	insertAt := lastEnd
	lockAt := -1
	for k := 0; k <= last; k++ {
		t := tokens[k]
		if t.depth != 0 {
			continue
		}
		switch {
		case t.word == "LIMIT":
			return limitHasOwn, 0
		case t.word == "INTO":
			return limitOther, 0
		case lockAt < 0:
			// FOR UPDATE / FOR SHARE, not an index hint's FOR JOIN/ORDER BY/GROUP BY;
			// LOCK IN SHARE MODE, not a column named lock.
			following := wordAt(k + 1)
			isFor := t.word == "FOR" && (following == "UPDATE" || following == "SHARE")
			isLock := t.word == "LOCK" && following == "IN" && wordAt(k+2) == "SHARE" && wordAt(k+3) == "MODE"
			if isFor || isLock {
				lockAt = t.before
			}
		}
	}
	// A LIMIT goes before FOR UPDATE / FOR SHARE / LOCK IN SHARE MODE, and
	// before any comment in front of it.
	if lockAt >= 0 {
		insertAt = lockAt
	}
	return limitPlain, insertAt
}

// HasLimit reports whether a SELECT/WITH statement has its own top-level LIMIT.
func HasLimit(sql string) bool {
	kind, _ := analyseLimit(sql)
	return kind == limitHasOwn
}

// ApplyLimit prepares a statement for sending: a plain SELECT gets `LIMIT
// limit` (limit <= 0 disables that). It returns the SQL to send (unchanged
// unless a LIMIT was added) and LimitAdded, LimitExplicit when the statement
// has its own LIMIT, or "".
func ApplyLimit(sql string, limit int) (string, string) {
	kind, insertAt := analyseLimit(sql)
	if kind == limitHasOwn {
		return sql, LimitExplicit
	}
	if kind != limitPlain || limit <= 0 {
		return sql, ""
	}
	// Keep what follows the insert point (a semicolon, a trailing comment,
	// FOR UPDATE ...) after the LIMIT.
	before := trimSpaceRight(sql[:insertAt])
	after := sql[len(before):]
	sep := ""
	if after != "" && !isSpace(after[0]) && after[0] != ';' {
		sep = " "
	}
	return fmt.Sprintf("%s LIMIT %d%s%s", before, limit, sep, after), LimitAdded
}
