package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"

	"github.com/cristianradulescu/abcql-backend/internal/dialect"
	"github.com/cristianradulescu/abcql-backend/internal/lsp"
)

// connectionFileEnv names the file holding the language server's connection
// request. Credentials never travel in LSP messages (the client's log records
// them) or in the environment (/proc/<pid>/environ keeps it for the life of
// the process): abcql.nvim writes the request, password included, to a 0600
// file in a 0700 directory and passes only its path. The server reads the
// file and deletes it while answering initialize.
const connectionFileEnv = "ABCQL_CONNECTION_FILE"

// runLSP serves the SQL language server on stdio until "exit".
func runLSP(in io.Reader, out io.Writer) int {
	server := lsp.New(lsp.Options{
		Connect: func() (*lsp.Connection, error) {
			return connectionFromFile(os.Getenv(connectionFileEnv))
		},
		Version: version,
	})
	return server.Run(in, out)
}

// connectionFromFile reads and deletes the connection file, and returns the
// connection the server loads its schema snapshots through.
func connectionFromFile(path string) (*lsp.Connection, error) {
	if path == "" {
		return nil, errors.New(connectionFileEnv + " is not set")
	}
	body, readErr := os.ReadFile(path)
	removeErr := os.Remove(path)
	if readErr != nil {
		return nil, fmt.Errorf("cannot read the connection file: %w", readErr)
	}
	if removeErr != nil {
		return nil, fmt.Errorf("cannot delete the connection file: %w", removeErr)
	}

	var req Request
	if err := json.Unmarshal(body, &req); err != nil {
		return nil, fmt.Errorf("cannot parse the connection file: %w", err)
	}
	d, err := dialect.For(req.Engine)
	if err != nil {
		return nil, err
	}
	return &lsp.Connection{
		Dialect: d,
		Snapshot: func(ctx context.Context) (*dialect.Snapshot, error) {
			db, err := openDB(&req)
			if err != nil {
				return nil, err
			}
			defer db.Close()
			return dialect.TakeSnapshot(ctx, d, db, req.Database, dialect.SnapshotOptions{Timeout: requestTimeout(&req)})
		},
	}, nil
}
