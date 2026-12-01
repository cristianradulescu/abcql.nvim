package lsp

import (
	"fmt"
	"regexp"
	"time"

	"github.com/cristianradulescu/abcql-backend/internal/sqltext"
)

const severityWarning = 2

// Diagnostic is an LSP diagnostic.
type Diagnostic struct {
	Range    Range  `json:"range"`
	Severity int    `json:"severity"`
	Source   string `json:"source"`
	Message  string `json:"message"`
}

// definingKeywords start statements whose tables may not exist yet.
var definingKeywords = map[string]bool{"CREATE": true, "RENAME": true}

// rangeAt is the document range of length bytes at a byte offset into a
// statement's text.
func rangeAt(doc *document, enc encoding, stmt *sqltext.Statement, offset, length int) Range {
	line, col := textPosition(stmt, offset)
	text := doc.line(line)
	return Range{
		Start: Position{Line: line, Character: enc.fromByte(text, col)},
		End:   Position{Line: line, Character: enc.fromByte(text, col+length)},
	}
}

// diagnostics are the warnings for a document: statements that affect every
// row of a table (unless lintDangerous is off) and, once the schema is
// loaded, tables it doesn't have (CTE names and CREATE/RENAME statements
// excepted).
func diagnostics(doc *document, cache *Cache, enc encoding, lintDangerous bool, datasource string) []Diagnostic {
	out := []Diagnostic{}
	if lintDangerous {
		for i := range doc.stmts {
			st := &doc.stmts[i]
			if d := sqltext.Dangerous(st.Text); d != nil {
				out = append(out, Diagnostic{
					Range:    rangeAt(doc, enc, st, d.Pos-1, len(d.Keyword)),
					Severity: severityWarning,
					Source:   "abcql",
					Message:  d.Message,
				})
			}
		}
	}
	if cache == nil {
		return out
	}
	for i := range doc.stmts {
		st := &doc.stmts[i]
		if definingKeywords[sqltext.FirstKeyword(st.Text)] {
			continue
		}
		for _, name := range sqltext.TableNames(st.Text) {
			if _, _, ok := cache.FindTable(name, ""); ok {
				continue
			}
			re := regexp.MustCompile(`(^|[^A-Za-z0-9_])(` + regexp.QuoteMeta(name) + `)($|[^A-Za-z0-9_])`)
			m := re.FindStringSubmatchIndex(st.Text)
			if m == nil {
				continue
			}
			out = append(out, Diagnostic{
				Range:    rangeAt(doc, enc, st, m[4], len(name)),
				Severity: severityWarning,
				Source:   "abcql",
				Message:  fmt.Sprintf("Unknown table '%s' in datasource '%s'", name, datasource),
			})
		}
	}
	return out
}

// scheduleDiagnostics publishes a document's diagnostics after the debounce,
// restarting it on every change.
func (s *Server) scheduleDiagnostics(uri string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if t := s.timers[uri]; t != nil {
		t.Stop()
	}
	var timer *time.Timer
	timer = time.AfterFunc(s.opts.Debounce, func() {
		s.mu.Lock()
		current := s.timers[uri] == timer
		if current {
			delete(s.timers, uri)
		}
		s.mu.Unlock()
		if current {
			s.publishDiagnostics(uri)
		}
	})
	s.timers[uri] = timer
}

// publishDiagnostics computes and sends a document's diagnostics now.
func (s *Server) publishDiagnostics(uri string) {
	s.mu.Lock()
	doc, cache, enc, init := s.docs[uri], s.cache, s.enc, s.init
	s.mu.Unlock()
	if doc == nil || s.ctx.Err() != nil {
		return
	}
	lint := init.LintDangerous == nil || *init.LintDangerous
	diags := diagnostics(doc, cache, enc, lint, init.Datasource)
	_ = s.out.notify("textDocument/publishDiagnostics", map[string]any{"uri": uri, "diagnostics": diags})
}
