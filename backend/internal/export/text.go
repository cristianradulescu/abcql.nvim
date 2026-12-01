package export

import (
	"regexp"
	"strings"
	"unicode"
	"unicode/utf8"
)

var (
	lineBreaks    = regexp.MustCompile(`[\r\n]+`)
	numberRe      = regexp.MustCompile(`^-?[1-9][0-9]*\.?[0-9]*$`)
	zeroRe        = regexp.MustCompile(`^-?0\.?[0-9]*$`)
	leadingZeroRe = regexp.MustCompile(`^-?0[0-9]`)
	hexRe         = regexp.MustCompile(`^0x[0-9A-Fa-f]+$`)
)

// wide are the East Asian Wide and Fullwidth ranges a terminal shows in two
// cells (CJK, Hangul, fullwidth forms, emoji).
var wide = [][2]rune{
	{0x1100, 0x115F}, {0x231A, 0x231B}, {0x2329, 0x232A}, {0x23E9, 0x23EC}, {0x23F0, 0x23F0}, {0x23F3, 0x23F3},
	{0x25FD, 0x25FE}, {0x2614, 0x2615}, {0x2648, 0x2653}, {0x267F, 0x267F}, {0x2693, 0x2693}, {0x26A1, 0x26A1},
	{0x26AA, 0x26AB}, {0x26BD, 0x26BE}, {0x26C4, 0x26C5}, {0x26CE, 0x26CE}, {0x26D4, 0x26D4}, {0x26EA, 0x26EA},
	{0x26F2, 0x26F3}, {0x26F5, 0x26F5}, {0x26FA, 0x26FA}, {0x26FD, 0x26FD}, {0x2705, 0x2705}, {0x270A, 0x270B},
	{0x2728, 0x2728}, {0x274C, 0x274C}, {0x274E, 0x274E}, {0x2753, 0x2755}, {0x2757, 0x2757}, {0x2795, 0x2797},
	{0x27B0, 0x27B0}, {0x27BF, 0x27BF}, {0x2B1B, 0x2B1C}, {0x2B50, 0x2B50}, {0x2B55, 0x2B55}, {0x2E80, 0x303E},
	{0x3041, 0x33FF}, {0x3400, 0x4DBF}, {0x4E00, 0x9FFF}, {0xA000, 0xA4CF}, {0xA960, 0xA97F}, {0xAC00, 0xD7A3},
	{0xF900, 0xFAFF}, {0xFE10, 0xFE19}, {0xFE30, 0xFE6F}, {0xFF00, 0xFF60}, {0xFFE0, 0xFFE6}, {0x16FE0, 0x18CFF},
	{0x1B000, 0x1B2FF}, {0x1F004, 0x1F004}, {0x1F0CF, 0x1F0CF}, {0x1F18E, 0x1F18E}, {0x1F191, 0x1F19A},
	{0x1F200, 0x1F251}, {0x1F300, 0x1F64F}, {0x1F680, 0x1F6FF}, {0x1F7E0, 0x1F7EB}, {0x1F90C, 0x1F9FF},
	{0x1FA70, 0x1FAFF}, {0x20000, 0x2FFFD}, {0x30000, 0x3FFFD},
}

func runeWidth(r rune) int {
	if r == 0 || unicode.In(r, unicode.Mn, unicode.Me, unicode.Cf) {
		return 0
	}
	for _, w := range wide {
		if r >= w[0] && r <= w[1] {
			return 2
		}
		if r < w[0] {
			break
		}
	}
	return 1
}

// DisplayWidth is the number of terminal cells s takes, like Neovim's
// strdisplaywidth for text without tabs (ambiguous-width characters count
// as one cell, Neovim's default 'ambiwidth').
func DisplayWidth(s string) int {
	n := 0
	for _, r := range s {
		n += runeWidth(r)
	}
	return n
}

// jsonString encodes s as a JSON string the way jq prints it: quotes,
// backslashes and control characters escaped, everything else (non-ASCII
// included) as is; invalid UTF-8 becomes U+FFFD.
func jsonString(s string) string {
	s = strings.ToValidUTF8(s, string(utf8.RuneError))
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		case '\b':
			b.WriteString(`\b`)
		case '\f':
			b.WriteString(`\f`)
		default:
			if c < 0x20 || c == 0x7f {
				b.WriteString(`\u00`)
				b.WriteByte("0123456789abcdef"[c>>4])
				b.WriteByte("0123456789abcdef"[c&0xf])
			} else {
				b.WriteByte(c)
			}
		}
	}
	b.WriteByte('"')
	return b.String()
}

// jsonValue encodes a cell: a string, null, or a number or boolean as is.
func jsonValue(row []any, i int) string {
	if i < 0 || i >= len(row) || row[i] == nil {
		return "null"
	}
	switch v := row[i].(type) {
	case string:
		return jsonString(v)
	case bool, float64:
		s, _ := cell(row, i)
		return s
	}
	s, _ := cell(row, i)
	return jsonString(s)
}

// jsonLines is an array of objects, one per row, keyed by the headers in
// column order and indented by two spaces, as `jq .` prints it. A header
// that repeats (a join) keeps its first position and its last value, like
// jq.
func jsonLines(req *Request) ([]string, error) {
	type key struct {
		name string
		col  int // the last column with this name
	}
	var keys []key
	pos := map[string]int{}
	for i, h := range req.Headers {
		if k, ok := pos[h]; ok {
			keys[k].col = i
			continue
		}
		pos[h] = len(keys)
		keys = append(keys, key{h, i})
	}
	if len(req.Rows) == 0 {
		return []string{"[]"}, nil
	}
	lines := []string{"["}
	for r, row := range req.Rows {
		end := ","
		if r == len(req.Rows)-1 {
			end = ""
		}
		if len(keys) == 0 {
			lines = append(lines, "  {}"+end)
			continue
		}
		lines = append(lines, "  {")
		for k, key := range keys {
			sep := ","
			if k == len(keys)-1 {
				sep = ""
			}
			lines = append(lines, "    "+jsonString(key.name)+": "+jsonValue(row, key.col)+sep)
		}
		lines = append(lines, "  }"+end)
	}
	return append(lines, "]"), nil
}
