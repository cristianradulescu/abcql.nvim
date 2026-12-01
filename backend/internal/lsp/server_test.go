package lsp

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"io"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/cristianradulescu/abcql-backend/internal/dialect"
)

// testClient drives a Server over in-memory pipes.
type testClient struct {
	t        *testing.T
	in       *io.PipeWriter
	out      *writer
	incoming chan *message
	pending  []*message // notifications not consumed yet
	nextID   int
	exit     chan int
}

func startServer(t *testing.T, opts Options) *testClient {
	t.Helper()
	serverIn, clientOut := io.Pipe()
	clientIn, serverOut := io.Pipe()
	c := &testClient{t: t, in: clientOut, out: &writer{out: clientOut}, incoming: make(chan *message, 100), exit: make(chan int, 1)}
	go func() {
		c.exit <- New(opts).Run(serverIn, serverOut)
		serverOut.Close()
	}()
	go func() {
		r := bufio.NewReader(clientIn)
		for {
			msg, err := readMessage(r)
			if err != nil {
				close(c.incoming)
				return
			}
			c.incoming <- msg
		}
	}()
	t.Cleanup(func() { clientOut.Close() })
	return c
}

func (c *testClient) next() *message {
	c.t.Helper()
	select {
	case msg, ok := <-c.incoming:
		if !ok {
			c.t.Fatal("server closed its output")
		}
		return msg
	case <-time.After(5 * time.Second):
		c.t.Fatal("timed out waiting for the server")
	}
	return nil
}

// request sends a request and returns its response, keeping notifications
// that arrive meanwhile.
func (c *testClient) request(method string, params any) *message {
	c.t.Helper()
	c.nextID++
	id := json.RawMessage(itoa(c.nextID))
	raw, _ := json.Marshal(params)
	if err := c.out.write(&message{ID: id, Method: method, Params: raw}); err != nil {
		c.t.Fatal(err)
	}
	for {
		msg := c.next()
		if msg.Method != "" {
			c.pending = append(c.pending, msg)
			continue
		}
		if string(msg.ID) != string(id) {
			c.t.Fatalf("response to %s, want %s", msg.ID, id)
		}
		return msg
	}
}

func (c *testClient) notify(method string, params any) {
	c.t.Helper()
	if err := c.out.notify(method, params); err != nil {
		c.t.Fatal(err)
	}
}

// waitFor returns the next notification of method that satisfies ok.
func (c *testClient) waitFor(method string, ok func(json.RawMessage) bool) json.RawMessage {
	c.t.Helper()
	for i, msg := range c.pending {
		if msg.Method == method && ok(msg.Params) {
			c.pending = append(c.pending[:i], c.pending[i+1:]...)
			return msg.Params
		}
	}
	for {
		msg := c.next()
		if msg.Method == method && ok(msg.Params) {
			return msg.Params
		}
	}
}

type publishParams struct {
	URI         string       `json:"uri"`
	Diagnostics []Diagnostic `json:"diagnostics"`
}

func diagnosticsFor(uri string, n int) func(json.RawMessage) bool {
	return func(raw json.RawMessage) bool {
		var p publishParams
		return json.Unmarshal(raw, &p) == nil && p.URI == uri && len(p.Diagnostics) == n
	}
}

func any_(json.RawMessage) bool { return true }

func TestServerProtocol(t *testing.T) {
	var loads atomic.Int32
	c := startServer(t, Options{
		Debounce: 10 * time.Millisecond,
		Version:  "test",
		Connect: func() (*Connection, error) {
			return &Connection{Dialect: dialect.MySQL{}, Snapshot: func(context.Context) (*dialect.Snapshot, error) {
				loads.Add(1)
				return shopSnapshot(), nil
			}}, nil
		},
	})

	if resp := c.request("textDocument/completion", map[string]any{}); resp.Error == nil || resp.Error.Code != codeServerNotInitialized {
		t.Errorf("before initialize: %+v", resp)
	}

	resp := c.request("initialize", map[string]any{
		"capabilities":          map[string]any{"general": map[string]any{"positionEncodings": []string{"utf-16", "utf-8"}}},
		"initializationOptions": map[string]any{"datasource": "dev", "engine": "mysql", "database": "shop"},
	})
	var init struct {
		Capabilities struct {
			PositionEncoding string `json:"positionEncoding"`
		} `json:"capabilities"`
		ServerInfo struct {
			Version string `json:"version"`
		} `json:"serverInfo"`
	}
	if resp.Error != nil || json.Unmarshal(resp.Result, &init) != nil || init.Capabilities.PositionEncoding != "utf-8" || init.ServerInfo.Version != "test" {
		t.Fatalf("initialize: %+v %s", resp.Error, resp.Result)
	}
	c.notify("initialized", map[string]any{})
	status := c.waitFor("abcql/schemaLoaded", any_)
	if !strings.Contains(string(status), `"status":"loaded"`) {
		t.Errorf("schemaLoaded: %s", status)
	}

	uri := "file:///tmp/a.sql"
	c.notify("textDocument/didOpen", map[string]any{"textDocument": map[string]any{
		"uri": uri, "languageId": "sql", "version": 1, "text": "SELECT  FROM Employees;\nSELECT * FROM ghost;\n",
	}})
	c.waitFor("textDocument/publishDiagnostics", diagnosticsFor(uri, 1))

	resp = c.request("textDocument/completion", map[string]any{
		"textDocument": map[string]any{"uri": uri}, "position": map[string]any{"line": 0, "character": 7},
	})
	var items []CompletionItem
	if resp.Error != nil || json.Unmarshal(resp.Result, &items) != nil || find(items, "first_name") == nil {
		t.Errorf("completion: %+v %s", resp.Error, resp.Result)
	}

	c.notify("textDocument/didChange", map[string]any{
		"textDocument":   map[string]any{"uri": uri, "version": 2},
		"contentChanges": []map[string]any{{"text": "DELETE FROM ghost;\n"}},
	})
	c.waitFor("textDocument/publishDiagnostics", diagnosticsFor(uri, 2))

	resp = c.request("abcql/refreshSchema", nil)
	if resp.Error != nil || !strings.Contains(string(resp.Result), `"status":"loaded"`) || loads.Load() != 2 {
		t.Errorf("refreshSchema: %+v %s (loads %d)", resp.Error, resp.Result, loads.Load())
	}
	// The reload republishes the open document's diagnostics.
	c.waitFor("textDocument/publishDiagnostics", diagnosticsFor(uri, 2))

	resp = c.request("abcql/schemaStatus", nil)
	if !strings.Contains(string(resp.Result), `"status":"loaded"`) {
		t.Errorf("schemaStatus: %s", resp.Result)
	}

	if resp = c.request("textDocument/nonsense", nil); resp.Error == nil || resp.Error.Code != codeMethodNotFound {
		t.Errorf("unknown method: %+v", resp)
	}

	c.notify("textDocument/didClose", map[string]any{"textDocument": map[string]any{"uri": uri}})
	c.waitFor("textDocument/publishDiagnostics", diagnosticsFor(uri, 0))

	if resp = c.request("shutdown", nil); resp.Error != nil || string(resp.Result) != "null" {
		t.Errorf("shutdown: %+v %s", resp.Error, resp.Result)
	}
	c.notify("exit", nil)
	if code := <-c.exit; code != 0 {
		t.Errorf("exit code %d", code)
	}
}

func TestServerConnectFailure(t *testing.T) {
	c := startServer(t, Options{Connect: func() (*Connection, error) {
		return nil, errors.New("connection file missing")
	}})
	resp := c.request("initialize", map[string]any{})
	if resp.Error == nil || !strings.Contains(resp.Error.Message, "connection file missing") {
		t.Fatalf("initialize: %+v", resp)
	}
	c.notify("exit", nil)
	if code := <-c.exit; code != 1 {
		t.Errorf("exit without shutdown: code %d", code)
	}
}

func TestServerSchemaFailure(t *testing.T) {
	c := startServer(t, Options{Connect: func() (*Connection, error) {
		return &Connection{Dialect: dialect.MySQL{}, Snapshot: func(context.Context) (*dialect.Snapshot, error) {
			return nil, errors.New("access denied")
		}}, nil
	}})
	c.request("initialize", map[string]any{})
	c.notify("initialized", map[string]any{})
	status := c.waitFor("abcql/schemaLoaded", any_)
	if !strings.Contains(string(status), `"status":"error"`) || !strings.Contains(string(status), "access denied") {
		t.Errorf("schemaLoaded: %s", status)
	}
}

func TestServerPartialSchema(t *testing.T) {
	c := startServer(t, Options{Connect: func() (*Connection, error) {
		return &Connection{Dialect: dialect.MySQL{}, Snapshot: func(context.Context) (*dialect.Snapshot, error) {
			snap := shopSnapshot()
			snap.Databases = append(snap.Databases, "broken")
			snap.Errors = map[string]string{"broken": "Failed to load tables for database 'broken': nope"}
			return snap, nil
		}}, nil
	}})
	c.request("initialize", map[string]any{})
	c.notify("initialized", map[string]any{})
	status := c.waitFor("abcql/schemaLoaded", any_)
	if !strings.Contains(string(status), `"status":"loaded"`) || !strings.Contains(string(status), "database 'broken'") {
		t.Errorf("schemaLoaded: %s", status)
	}
}
