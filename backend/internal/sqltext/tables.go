package sqltext

import (
	"regexp"
	"strings"
)

// isRefChar is [%w_.`], the characters of a possibly qualified, quoted table
// reference.
func isRefChar(c byte) bool {
	return isWordChar(c) || c == '.' || c == '`'
}

var (
	qualifiedNameRe = regexp.MustCompile("\\.`?([A-Za-z0-9_]+)`?$")
	plainNameRe     = regexp.MustCompile("^`?([A-Za-z0-9_]+)`?$")
	cteRe           = regexp.MustCompile("^[ \\t\\n\\v\\f\\r]*,?[ \\t\\n\\v\\f\\r]*`?([A-Za-z0-9_]+)`?[ \\t\\n\\v\\f\\r]+[Aa][Ss][ \\t\\n\\v\\f\\r]*\\(")
)

// keywordAt reports whether the uppercase keyword kw starts at byte i of
// up as a whole word followed by white space, and returns the index after
// that white space.
func keywordAt(up string, i int, kw string) (int, bool) {
	if !strings.HasPrefix(up[i:], kw) || (i > 0 && isWordChar(up[i-1])) {
		return 0, false
	}
	j := i + len(kw)
	k := j
	for k < len(up) && isSpace(up[k]) {
		k++
	}
	if k == j {
		return 0, false
	}
	return k, true
}

// CTENames returns the names introduced by `WITH name AS (...)` common table
// expressions.
func CTENames(text string) []string {
	names := []string{}
	up := upper(text)
	init := -1
	forEachKeyword(up, "WITH", func(end int) bool {
		init = end
		return false
	})
	if init < 0 {
		return names
	}
	// WITH a AS (...), b AS (...) SELECT ...
	for init <= len(text) {
		m := cteRe.FindStringSubmatchIndex(text[init:])
		if m == nil {
			break
		}
		names = append(names, text[init+m[2]:init+m[3]])
		// Skip the balanced parenthesis block that starts at the match's `(`.
		depth := 0
		i := init + m[1] - 1
		for i < len(text) {
			if text[i] == '(' {
				depth++
			} else if text[i] == ')' {
				depth--
				if depth == 0 {
					break
				}
			}
			i++
		}
		init = i + 1
	}
	return names
}

// TableNames returns the tables a statement references after FROM, JOIN,
// INTO or UPDATE, in their original case, without database qualifiers or CTE
// names, each once (case-insensitively), grouped by keyword in that order.
func TableNames(text string) []string {
	tables := []string{}
	seen := map[string]bool{}
	for _, name := range CTENames(text) {
		seen[lower(name)] = true
	}

	add := func(ref string) {
		m := qualifiedNameRe.FindStringSubmatch(ref)
		if m == nil {
			m = plainNameRe.FindStringSubmatch(ref)
		}
		if m == nil {
			return
		}
		if key := lower(m[1]); !seen[key] {
			seen[key] = true
			tables = append(tables, m[1])
		}
	}

	up := upper(text)
	for _, kw := range []string{"FROM", "JOIN", "INTO", "UPDATE"} {
		forEachKeyword(up, kw, func(end int) bool {
			j := end
			for j < len(text) && isRefChar(text[j]) {
				j++
			}
			if j > end {
				add(text[end:j])
			}
			return true
		})
	}
	return tables
}

// forEachKeyword calls f with the index after each whole-word occurrence of
// the uppercase keyword kw in up that is followed by white space (and after
// that white space), left to right, the next search starting there, until f
// returns false.
func forEachKeyword(up, kw string, f func(end int) bool) {
	i := 0
	for {
		k := strings.Index(up[i:], kw)
		if k < 0 {
			return
		}
		if end, ok := keywordAt(up, i+k, kw); ok {
			if !f(end) {
				return
			}
			i = end
		} else {
			i += k + 1
		}
	}
}
