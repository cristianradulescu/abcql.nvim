package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
	"net/textproto"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

func writeConnectionFile(t *testing.T, req any) string {
	t.Helper()
	body, err := json.Marshal(req)
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(t.TempDir(), "connection.json")
	if err := os.WriteFile(path, body, 0o600); err != nil {
		t.Fatal(err)
	}
	return path
}

func TestConnectionFromFile(t *testing.T) {
	path := writeConnectionFile(t, map[string]any{"engine": "sqlite", "database": "/nowhere.db"})
	conn, err := connectionFromFile(path)
	if err != nil || conn.Dialect == nil {
		t.Fatalf("connectionFromFile: %v", err)
	}
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Errorf("the connection file still exists (%v)", err)
	}

	if _, err := connectionFromFile(path); err == nil || !strings.Contains(err.Error(), "cannot read the connection file") {
		t.Errorf("missing file: %v", err)
	}
	if _, err := connectionFromFile(""); err == nil || !strings.Contains(err.Error(), connectionFileEnv) {
		t.Errorf("unset: %v", err)
	}
	bad := writeConnectionFile(t, map[string]any{"engine": "oracle"})
	if _, err := connectionFromFile(bad); err == nil || !strings.Contains(err.Error(), "unsupported engine") {
		t.Errorf("bad engine: %v", err)
	}
}

// lspPipe is a minimal LSP client for the lsp command.
type lspPipe struct {
	t  *testing.T
	w  io.Writer
	r  *bufio.Reader
	id int
}

func (p *lspPipe) send(id int, method string, params any) {
	msg := map[string]any{"jsonrpc": "2.0", "method": method, "params": params}
	if id > 0 {
		msg["id"] = id
	}
	body, _ := json.Marshal(msg)
	fmt.Fprintf(p.w, "Content-Length: %d\r\n\r\n%s", len(body), body)
}

func (p *lspPipe) read() map[string]json.RawMessage {
	p.t.Helper()
	header, err := textproto.NewReader(p.r).ReadMIMEHeader()
	if err != nil {
		p.t.Fatalf("reading header: %v", err)
	}
	n, _ := strconv.Atoi(header.Get("Content-Length"))
	body := make([]byte, n)
	if _, err := io.ReadFull(p.r, body); err != nil {
		p.t.Fatal(err)
	}
	var msg map[string]json.RawMessage
	if err := json.Unmarshal(body, &msg); err != nil {
		p.t.Fatal(err)
	}
	return msg
}

// call sends a request and returns its result, skipping notifications.
func (p *lspPipe) call(method string, params any) json.RawMessage {
	p.t.Helper()
	p.id++
	p.send(p.id, method, params)
	for {
		msg := p.read()
		if _, ok := msg["method"]; ok {
			continue
		}
		if e, ok := msg["error"]; ok {
			p.t.Fatalf("%s: %s", method, e)
		}
		return msg["result"]
	}
}

// waitNotification returns the params of the next notification of method.
func (p *lspPipe) waitNotification(method string) json.RawMessage {
	p.t.Helper()
	for {
		msg := p.read()
		if string(msg["method"]) == strconv.Quote(method) {
			return msg["params"]
		}
	}
}

func TestLSPCommandSQLite(t *testing.T) {
	db := newSQLiteFile(t)
	mustExec(t, db, "CREATE TABLE customers (id INTEGER PRIMARY KEY, name TEXT)")
	mustExec(t, db, "CREATE TABLE orders (id INTEGER PRIMARY KEY, customer_id INTEGER REFERENCES customers(id))")
	path := writeConnectionFile(t, map[string]any{"engine": "sqlite", "database": db})
	t.Setenv(connectionFileEnv, path)

	inR, inW := io.Pipe()
	outR, outW := io.Pipe()
	done := make(chan int, 1)
	go func() {
		done <- run([]string{"lsp"}, inR, outW, io.Discard)
		outW.Close()
	}()
	p := &lspPipe{t: t, w: inW, r: bufio.NewReader(outR)}

	p.call("initialize", map[string]any{
		"capabilities":          map[string]any{"general": map[string]any{"positionEncodings": []string{"utf-8"}}},
		"initializationOptions": map[string]any{"datasource": "app", "engine": "sqlite", "database": "main"},
	})
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Errorf("the connection file outlived initialize (%v)", err)
	}
	p.send(0, "initialized", map[string]any{})
	if status := p.waitNotification("abcql/schemaLoaded"); !strings.Contains(string(status), `"loaded"`) {
		t.Fatalf("schemaLoaded: %s", status)
	}

	uri := "file:///tmp/app.sql"
	p.send(0, "textDocument/didOpen", map[string]any{"textDocument": map[string]any{
		"uri": uri, "languageId": "sql", "version": 1, "text": "SELECT  FROM orders o JOIN ",
	}})
	result := p.call("textDocument/completion", map[string]any{
		"textDocument": map[string]any{"uri": uri}, "position": map[string]any{"line": 0, "character": 7},
	})
	if !strings.Contains(string(result), `"label":"customer_id"`) {
		t.Errorf("completion: %s", result)
	}
	result = p.call("textDocument/completion", map[string]any{
		"textDocument": map[string]any{"uri": uri}, "position": map[string]any{"line": 0, "character": 27},
	})
	if !strings.Contains(string(result), `"label":"customers c ON c.id = o.customer_id"`) {
		t.Errorf("join completion: %s", result)
	}

	result = p.call("abcql/follow", map[string]any{
		"query": "SELECT * FROM orders", "database": "main", "headers": []string{"id", "customer_id"},
		"column": 1, "row": []any{"1", "7"},
	})
	if !strings.Contains(string(result), `"sql":"SELECT * FROM \"customers\" WHERE \"id\" = 7"`) {
		t.Errorf("follow: %s", result)
	}

	p.call("shutdown", nil)
	p.send(0, "exit", nil)
	select {
	case code := <-done:
		if code != 0 {
			t.Errorf("exit code %d", code)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("the server did not exit")
	}
}
