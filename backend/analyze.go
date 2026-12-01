package main

import (
	"encoding/json"
	"fmt"
	"runtime"
	"sync"

	"github.com/cristianradulescu/abcql-backend/internal/sqltext"
)

// analyzeRequest is the input of "abcql-backend analyze".
type analyzeRequest struct {
	// Text is split into statements, unless Statements is given.
	Text string `json:"text"`
	// Statements are pre-split statements (abcql.nvim splits with tree-sitter
	// when it can); blank ones are dropped.
	Statements []sqltext.Statement `json:"statements"`
	// Cursor selects CursorIndex: 1-indexed line, 0-based byte column.
	Cursor *struct {
		Line flexInt `json:"line"`
		Col  flexInt `json:"col"`
	} `json:"cursor"`
	// AutoLimit is the LIMIT added to a plain SELECT; 0 disables it.
	AutoLimit flexInt `json:"auto_limit"`
}

// limitInfo is what auto-LIMIT does to a statement.
type limitInfo struct {
	// Status is "added", "explicit" (the statement has its own LIMIT) or absent.
	Status string `json:"status,omitempty"`
	// SQL is the statement to send.
	SQL string `json:"sql"`
}

// analyzedStatement is one statement with the facts abcql.nvim decides on.
// Every fact is derived from Text alone.
type analyzedStatement struct {
	sqltext.Statement
	FirstKeyword   string          `json:"first_keyword,omitempty"`
	IsWrite        bool            `json:"is_write"`
	SchemaChange   bool            `json:"schema_change"`
	ImplicitCommit string          `json:"implicit_commit,omitempty"`
	Dangerous      *sqltext.Danger `json:"dangerous,omitempty"`
	Limit          limitInfo       `json:"limit"`
	Tables         []string        `json:"tables"`
}

// analyzeResponse is the output of "abcql-backend analyze".
type analyzeResponse struct {
	// Statements is empty when the input was blank.
	Statements []analyzedStatement `json:"statements"`
	// CursorIndex is the 0-based index of the statement under the cursor
	// (on a line between statements, the next one); absent when there is
	// none or no cursor was given.
	CursorIndex *int `json:"cursor_index,omitempty"`
}

func init() {
	commands["analyze"] = runAnalyze
}

func runAnalyze(raw json.RawMessage) (any, error) {
	var req analyzeRequest
	if err := json.Unmarshal(raw, &req); err != nil {
		return nil, fmt.Errorf("failed to parse request JSON: %w", err)
	}
	return analyze(&req), nil
}

func analyze(req *analyzeRequest) *analyzeResponse {
	var stmts []sqltext.Statement
	if req.Statements != nil {
		for _, s := range req.Statements {
			if !sqltext.IsBlank(s.Text) {
				stmts = append(stmts, s)
			}
		}
	} else {
		stmts = sqltext.Scan(req.Text)
	}

	// A statement Scan produced holds no other statement, so the dangerous
	// lint needn't split it again.
	presplit := req.Statements != nil
	resp := &analyzeResponse{Statements: make([]analyzedStatement, len(stmts))}
	forEachChunk(len(stmts), func(i int) {
		resp.Statements[i] = analyzeStatement(stmts[i], int(req.AutoLimit), presplit)
	})
	if req.Cursor != nil {
		if i := sqltext.AtLine(stmts, int(req.Cursor.Line)); i >= 0 {
			resp.CursorIndex = &i
		}
	}
	return resp
}

func analyzeStatement(s sqltext.Statement, autoLimit int, presplit bool) analyzedStatement {
	sql, status := sqltext.ApplyLimit(s.Text, autoLimit)
	danger := sqltext.Dangerous(s.Text)
	if presplit {
		// Text may hold several statements when it was passed pre-split.
		danger = sqltext.FirstDangerous(s.Text)
	}
	return analyzedStatement{
		Statement:      s,
		FirstKeyword:   sqltext.FirstKeyword(s.Text),
		IsWrite:        sqltext.IsWrite(s.Text),
		SchemaChange:   sqltext.SchemaChange(s.Text),
		ImplicitCommit: sqltext.ImplicitCommit(s.Text),
		Dangerous:      danger,
		Limit:          limitInfo{Status: status, SQL: sql},
		Tables:         sqltext.TableNames(s.Text),
	}
}

// parallelMin is the number of statements from which analyze spreads the work
// over several goroutines: a whole buffer is analysed while the user waits.
const parallelMin = 64

// forEachChunk calls f for every index in [0, n), concurrently in contiguous
// chunks when n is large enough to be worth it.
func forEachChunk(n int, f func(i int)) {
	workers := runtime.GOMAXPROCS(0)
	if n < parallelMin || workers < 2 {
		for i := 0; i < n; i++ {
			f(i)
		}
		return
	}
	size := (n + workers - 1) / workers
	var wg sync.WaitGroup
	for start := 0; start < n; start += size {
		end := min(start+size, n)
		wg.Add(1)
		go func() {
			defer wg.Done()
			for i := start; i < end; i++ {
				f(i)
			}
		}()
	}
	wg.Wait()
}
