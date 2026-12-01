// Package sqltext analyses SQL text without a database: it splits a buffer
// into statements, classifies them, flags dangerous ones, adds an automatic
// LIMIT and lists the tables a statement reads.
//
// It is a port of the Lua modules abcql.db.statements and abcql.db.limit and
// must behave the same byte for byte: positions are byte offsets, and the
// character classes are Lua's in the C locale (ASCII only), so a non-ASCII
// byte is never a letter, a digit or white space.
package sqltext

import "strings"

// Statement is one statement of a buffer.
type Statement struct {
	// Text is the statement without leading comments, trailing white space
	// or the terminating semicolon.
	Text string `json:"text"`
	// StartLine is the 1-indexed line of the statement's first token.
	StartLine int `json:"start_line"`
	// StartCol is the 0-based byte column of the first token on StartLine.
	StartCol int `json:"start_col"`
	// EndLine is the 1-indexed line of the terminating semicolon (or of the
	// end of the text, for a last statement without one).
	EndLine int `json:"end_line"`
}

// isSpace is Lua's %s: space, \t, \n, \v, \f, \r.
func isSpace(c byte) bool {
	return c == ' ' || (c >= '\t' && c <= '\r')
}

// isAlpha is Lua's %a in the C locale.
func isAlpha(c byte) bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
}

// isDigit is Lua's %d.
func isDigit(c byte) bool {
	return c >= '0' && c <= '9'
}

// isAlnum is Lua's %w in the C locale.
func isAlnum(c byte) bool {
	return isAlpha(c) || isDigit(c)
}

// isWordChar is [%w_].
func isWordChar(c byte) bool {
	return isAlnum(c) || c == '_'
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

// trimSpaceLeft and trimSpaceRight strip Lua %s white space.
func trimSpaceLeft(s string) string {
	i := 0
	for i < len(s) && isSpace(s[i]) {
		i++
	}
	return s[i:]
}

func trimSpaceRight(s string) string {
	i := len(s)
	for i > 0 && isSpace(s[i-1]) {
		i--
	}
	return s[:i]
}

// isAllSpace reports whether s is empty or only white space.
func isAllSpace(s string) bool {
	return trimSpaceLeft(s) == ""
}

// SkipLiteral reports whether a quoted string, backtick identifier or comment
// starts at byte i, and if so returns the index just after it. A `--` or `#`
// comment ends before its newline; anything unterminated runs to the end of
// the text. Backslash escapes and doubled quotes are honoured inside quotes
// (backslashes not inside backticks).
func SkipLiteral(text string, i int) (int, bool) {
	n := len(text)
	if i >= n {
		return 0, false
	}
	c := text[i]
	switch {
	case c == '\'' || c == '"' || c == '`':
		quote := c
		i++
		for i < n {
			ch := text[i]
			if ch == '\\' && quote != '`' {
				i += 2
			} else if ch == quote {
				if i+1 >= n || text[i+1] != quote {
					return i + 1, true
				}
				i += 2
			} else {
				i++
			}
		}
		return n, true
	case c == '#' || strings.HasPrefix(text[i:], "--"):
		if nl := strings.IndexByte(text[i:], '\n'); nl >= 0 {
			return i + nl, true
		}
		return n, true
	case strings.HasPrefix(text[i:], "/*"):
		if end := strings.Index(text[i+2:], "*/"); end >= 0 {
			return i + 2 + end + 2, true
		}
		return n, true
	}
	return 0, false
}

// StripLeadingComments removes leading white space and comments. An
// unterminated block comment is kept.
func StripLeadingComments(sql string) string {
	s := sql
	for {
		before := s
		s = trimSpaceLeft(s)
		if strings.HasPrefix(s, "--") || strings.HasPrefix(s, "#") {
			if nl := strings.IndexByte(s, '\n'); nl >= 0 {
				s = s[nl+1:]
			} else {
				s = ""
			}
		}
		if strings.HasPrefix(s, "/*") {
			if end := strings.Index(s[2:], "*/"); end >= 0 {
				s = s[2+end+2:]
			}
		}
		if s == before {
			return s
		}
	}
}

// IsBlank reports whether sql holds only white space and comments.
func IsBlank(sql string) bool {
	return isAllSpace(StripLeadingComments(sql))
}

// Scan splits text into statements on top-level semicolons (not inside
// quotes, backtick identifiers or comments). Several statements may share a
// line; chunks holding only white space and comments are dropped.
func Scan(text string) []Statement {
	statements := []Statement{}
	n := len(text)
	line := 1
	stmtStart := 0
	stmtStartLine := 1

	push := func(stop, stopLine int) {
		raw := text[stmtStart:stop]
		// Drop leading white space and comments so Text starts at real SQL
		// and StartLine points at it.
		stripped := StripLeadingComments(raw)
		if isAllSpace(stripped) {
			return
		}
		consumed := raw[:len(raw)-len(stripped)]
		start := stmtStart + len(consumed)
		lineStart := strings.LastIndexByte(text[:start], '\n') + 1
		statements = append(statements, Statement{
			Text:      trimSpaceRight(stripped),
			StartLine: stmtStartLine + strings.Count(consumed, "\n"),
			StartCol:  start - lineStart,
			EndLine:   stopLine,
		})
	}

	i := 0
	for i < n {
		c := text[i]
		if c == '\n' {
			line++
			i++
		} else if stop, ok := SkipLiteral(text, i); ok {
			// A line comment ends before its newline, which is counted above.
			line += strings.Count(text[i:stop], "\n")
			i = stop
		} else if c == ';' {
			push(i, line)
			i++
			stmtStart = i
			stmtStartLine = line
		} else {
			i++
		}
	}
	if stmtStart < n {
		push(n, line)
	}
	return statements
}

// AtLine returns the index of the statement under the 1-indexed line or, on
// a line between statements, of the next one; -1 past the last statement.
func AtLine(statements []Statement, line int) int {
	following := -1
	for i, stmt := range statements {
		if line >= stmt.StartLine && line <= stmt.EndLine {
			return i
		}
		if stmt.StartLine > line && following < 0 {
			following = i
		}
	}
	return following
}
