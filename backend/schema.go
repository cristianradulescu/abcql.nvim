package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"

	"github.com/cristianradulescu/abcql-backend/internal/dialect"
)

// schemaRequest is the input of "abcql-backend schema": the connection fields
// of an exec request plus the introspection to run.
type schemaRequest struct {
	Request
	// Op is databases, tables, columns, constraints, indexes or snapshot.
	Op     string `json:"op"`
	Target struct {
		Database string `json:"database"`
		Table    string `json:"table"`
		// Databases limits a snapshot to these databases.
		Databases []string `json:"databases"`
	} `json:"target"`
}

// schemaResponse wraps every op's result.
type schemaResponse struct {
	Result any `json:"result"`
}

func init() {
	commands["schema"] = runSchema
}

// openDB opens the request's engine.
func openDB(req *Request) (*sql.DB, error) {
	switch req.Engine {
	case "", "mysql":
		return openMySQL(req)
	case "sqlite":
		return openSQLite(req)
	}
	return nil, fmt.Errorf("unsupported engine %q", req.Engine)
}

func runSchema(raw json.RawMessage) (any, error) {
	var req schemaRequest
	if err := json.Unmarshal(raw, &req); err != nil {
		return nil, fmt.Errorf("failed to parse request JSON: %w", err)
	}
	d, err := dialect.For(req.Engine)
	if err != nil {
		return nil, err
	}
	if err := checkTarget(&req); err != nil {
		return nil, err
	}
	db, err := openDB(&req.Request)
	if err != nil {
		return nil, err
	}
	defer db.Close()

	result, err := introspect(context.Background(), d, db, &req)
	if err != nil {
		return nil, err
	}
	return schemaResponse{Result: result}, nil
}

// checkTarget validates the op and the target fields it needs before
// anything connects.
func checkTarget(req *schemaRequest) error {
	needs := map[string][]string{
		"databases": nil, "snapshot": nil,
		"tables":      {"database"},
		"columns":     {"database", "table"},
		"constraints": {"database", "table"},
		"indexes":     {"database", "table"},
	}
	fields, ok := needs[req.Op]
	if !ok {
		return fmt.Errorf("unknown schema op %q", req.Op)
	}
	for _, f := range fields {
		if (f == "database" && req.Target.Database == "") || (f == "table" && req.Target.Table == "") {
			return fmt.Errorf("schema op %q needs target.%s", req.Op, f)
		}
	}
	return nil
}

// introspect runs one op. Each op (each snapshot step) gets the request's
// timeout; introspection is never row-capped.
func introspect(ctx context.Context, d dialect.Dialect, q dialect.Querier, req *schemaRequest) (any, error) {
	timeout := requestTimeout(&req.Request)
	if req.Op == "snapshot" {
		return dialect.TakeSnapshot(ctx, d, q, req.Database, dialect.SnapshotOptions{
			Only:    req.Target.Databases,
			Timeout: timeout,
		})
	}

	ctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	db, table := req.Target.Database, req.Target.Table
	switch req.Op {
	case "databases":
		return d.Databases(ctx, q, req.Database)
	case "tables":
		return d.Tables(ctx, q, db)
	case "columns":
		return d.Columns(ctx, q, db, table)
	case "constraints":
		return d.Constraints(ctx, q, db, table)
	case "indexes":
		return d.Indexes(ctx, q, db, table)
	}
	return nil, errors.New("unreachable")
}
