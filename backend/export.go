package main

import (
	"encoding/json"
	"fmt"

	"github.com/cristianradulescu/abcql-backend/internal/export"
)

// exportRequest is the input of "abcql-backend export": a format and the
// rows to format, or {"op": "list"} for the available formats.
type exportRequest struct {
	Op string `json:"op"`
	export.Request
}

func init() {
	commands["export"] = runExport
}

func runExport(raw json.RawMessage) (any, error) {
	var req exportRequest
	if err := json.Unmarshal(raw, &req); err != nil {
		return nil, fmt.Errorf("failed to parse request JSON: %w", err)
	}
	switch req.Op {
	case "list":
		return export.Formats(), nil
	case "", "format":
		return export.Export(&req.Request)
	}
	return nil, fmt.Errorf("unknown export op %q", req.Op)
}
