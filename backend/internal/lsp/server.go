// Package lsp is abcql.nvim's SQL language server: completion, hover,
// symbols, code actions and diagnostics for SQL buffers attached to one
// datasource, plus the custom requests the plugin uses (schema reload and
// status, foreign-key follow). It speaks LSP 3.17 over stdio with full
// document sync; one server process serves one datasource.
//
// The schema cache is a dialect.Snapshot loaded in the background after
// "initialized" and reloaded on abcql/refreshSchema. Until it is loaded,
// completion offers keywords only and unknown tables aren't reported.
package lsp

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"io"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/cristianradulescu/abcql-backend/internal/dialect"
	"github.com/cristianradulescu/abcql-backend/internal/sqltext"
)

// DefaultDebounce is how long diagnostics wait after the last change.
const DefaultDebounce = 300 * time.Millisecond

// Connection is what the server needs from the datasource's connection.
type Connection struct {
	Dialect dialect.Dialect
	// Snapshot loads the whole schema (one connection pool per call).
	Snapshot func(ctx context.Context) (*dialect.Snapshot, error)
}

// Options configure a Server.
type Options struct {
	// Connect is called once, while answering initialize: it takes over the
	// connection credentials. An error fails initialize.
	Connect func() (*Connection, error)
	// Debounce delays diagnostics after a change; 0 means DefaultDebounce.
	Debounce time.Duration
	// Version is reported in serverInfo.
	Version string
}

// initOptions are the client's initializationOptions: settings that are no
// secret (credentials come through Options.Connect).
type initOptions struct {
	Datasource    string `json:"datasource"`
	Engine        string `json:"engine"`
	LintDangerous *bool  `json:"lint_dangerous"`
	// Database is the connection's default database: follow SQL qualifies a
	// table outside it.
	Database string `json:"database"`
}

// Schema load states reported by abcql/schemaStatus and abcql/schemaLoaded.
const (
	statusLoading = "loading"
	statusLoaded  = "loaded"
	statusError   = "error"
)

// SchemaStatus is the state of the schema cache.
type SchemaStatus struct {
	// Status is loading, loaded or error. A cache loaded earlier keeps
	// serving while a reload runs or after it failed.
	Status string `json:"status"`
	// Error explains a failed load, or the first database (in order) whose
	// tables or columns failed in a partial one ("loaded" with an error).
	Error    string `json:"error,omitempty"`
	LoadedAt int64  `json:"loaded_at,omitempty"`
}

// document is an open text document; it is replaced, never modified.
type document struct {
	uri   string
	text  string
	lines []string
	stmts []sqltext.Statement
}

func newDocument(uri, text string) *document {
	lines := strings.Split(text, "\n")
	for i, l := range lines {
		lines[i] = strings.TrimSuffix(l, "\r")
	}
	return &document{uri: uri, text: text, lines: lines, stmts: sqltext.Scan(text)}
}

// line returns a 0-based line, "" past the end.
func (d *document) line(n int) string {
	if n < 0 || n >= len(d.lines) {
		return ""
	}
	return d.lines[n]
}

// Server is one language server.
type Server struct {
	opts Options
	out  *writer

	ctx    context.Context
	cancel context.CancelFunc

	mu          sync.Mutex
	initialized bool
	shutdown    bool
	enc         encoding
	init        initOptions
	conn        *Connection
	docs        map[string]*document
	lastURI     string
	timers      map[string]*time.Timer

	cache   *Cache
	status  SchemaStatus
	loadGen int
	waiters []func(SchemaStatus)
}

// New creates a server.
func New(opts Options) *Server {
	if opts.Debounce <= 0 {
		opts.Debounce = DefaultDebounce
	}
	ctx, cancel := context.WithCancel(context.Background())
	return &Server{
		opts:   opts,
		ctx:    ctx,
		cancel: cancel,
		enc:    utf16Encoding,
		docs:   map[string]*document{},
		timers: map[string]*time.Timer{},
		status: SchemaStatus{Status: statusLoading},
	}
}

// Run serves the protocol on in/out until "exit" or end of input, and
// returns the process exit code: 0 after shutdown + exit, 1 otherwise.
func (s *Server) Run(in io.Reader, out io.Writer) int {
	s.out = &writer{out: out}
	defer s.stop()
	r := bufio.NewReader(in)
	for {
		msg, err := readMessage(r)
		if err != nil {
			var rerr *rpcError
			if errors.As(err, &rerr) {
				_ = s.out.reply(json.RawMessage("null"), nil, rerr)
				continue
			}
			// End of input, or a stream that can't be framed any more.
			return s.exitCode()
		}
		if msg.Method == "" {
			continue // a response; this server sends no requests
		}
		if msg.Method == "exit" {
			return s.exitCode()
		}
		if msg.ID == nil {
			s.handleNotification(msg.Method, msg.Params)
			continue
		}
		s.handleRequest(msg.ID, msg.Method, msg.Params)
	}
}

func (s *Server) exitCode() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.shutdown {
		return 0
	}
	return 1
}

// stop cancels a running schema load and the diagnostics timers.
func (s *Server) stop() {
	s.cancel()
	s.mu.Lock()
	defer s.mu.Unlock()
	for uri, t := range s.timers {
		t.Stop()
		delete(s.timers, uri)
	}
}

// handleRequest answers one request; abcql/refreshSchema answers later, when
// the reload is done.
func (s *Server) handleRequest(id json.RawMessage, method string, params json.RawMessage) {
	reply := func(result any, err *rpcError) {
		_ = s.out.reply(id, result, err)
	}

	s.mu.Lock()
	initialized, shut := s.initialized, s.shutdown
	s.mu.Unlock()
	if method == "initialize" {
		reply(s.initialize(params))
		return
	}
	if !initialized {
		reply(nil, &rpcError{Code: codeServerNotInitialized, Message: "server not initialized"})
		return
	}
	if shut {
		reply(nil, &rpcError{Code: codeInvalidRequest, Message: "server is shutting down"})
		return
	}

	switch method {
	case "shutdown":
		s.mu.Lock()
		s.shutdown = true
		s.mu.Unlock()
		reply(nil, nil)
	case "textDocument/completion":
		var p textDocumentPositionParams
		if decode(params, &p, reply) {
			reply(s.completion(p), nil)
		}
	case "textDocument/hover":
		var p textDocumentPositionParams
		if decode(params, &p, reply) {
			reply(s.hover(p), nil)
		}
	case "textDocument/documentSymbol":
		var p struct {
			TextDocument textDocumentIdentifier `json:"textDocument"`
		}
		if decode(params, &p, reply) {
			reply(s.documentSymbols(p.TextDocument.URI), nil)
		}
	case "workspace/symbol":
		var p struct {
			Query string `json:"query"`
		}
		if decode(params, &p, reply) {
			reply(s.workspaceSymbols(p.Query), nil)
		}
	case "textDocument/codeAction":
		var p codeActionParams
		if decode(params, &p, reply) {
			reply(s.codeActions(p), nil)
		}
	case "abcql/schemaStatus":
		reply(s.schemaStatus(), nil)
	case "abcql/refreshSchema":
		s.load(func(st SchemaStatus) { reply(st, nil) })
	case "abcql/follow":
		var p FollowParams
		if decode(params, &p, reply) {
			reply(s.follow(p), nil)
		}
	default:
		reply(nil, &rpcError{Code: codeMethodNotFound, Message: "method not found: " + method})
	}
}

// decode unmarshals params, replying with an error when they are invalid.
func decode(params json.RawMessage, v any, reply func(any, *rpcError)) bool {
	if len(params) == 0 {
		return true
	}
	if err := json.Unmarshal(params, v); err != nil {
		reply(nil, &rpcError{Code: codeInvalidParams, Message: "invalid params: " + err.Error()})
		return false
	}
	return true
}

type initializeParams struct {
	Capabilities struct {
		General struct {
			PositionEncodings []string `json:"positionEncodings"`
		} `json:"general"`
	} `json:"capabilities"`
	InitializationOptions initOptions `json:"initializationOptions"`
}

func (s *Server) initialize(params json.RawMessage) (any, *rpcError) {
	var p initializeParams
	if len(params) > 0 {
		if err := json.Unmarshal(params, &p); err != nil {
			return nil, &rpcError{Code: codeInvalidParams, Message: "invalid params: " + err.Error()}
		}
	}
	if s.opts.Connect == nil {
		return nil, &rpcError{Code: codeInternalError, Message: "abcql-backend lsp: no connection configured"}
	}
	conn, err := s.opts.Connect()
	if err != nil {
		return nil, &rpcError{Code: codeInternalError, Message: "abcql-backend lsp: " + err.Error()}
	}

	s.mu.Lock()
	s.conn = conn
	s.enc = chooseEncoding(p.Capabilities.General.PositionEncodings)
	s.init = p.InitializationOptions
	s.initialized = true
	enc := s.enc
	s.mu.Unlock()

	return map[string]any{
		"capabilities": map[string]any{
			"positionEncoding": enc,
			"textDocumentSync": map[string]any{"openClose": true, "change": 1},
			"completionProvider": map[string]any{
				"triggerCharacters": []string{"."},
				"resolveProvider":   false,
			},
			"hoverProvider":           true,
			"documentSymbolProvider":  true,
			"codeActionProvider":      true,
			"workspaceSymbolProvider": true,
		},
		"serverInfo": map[string]any{"name": "abcql-backend", "version": s.opts.Version},
	}, nil
}

func (s *Server) handleNotification(method string, params json.RawMessage) {
	switch method {
	case "initialized":
		s.load(nil)
	case "textDocument/didOpen":
		var p struct {
			TextDocument struct {
				URI  string `json:"uri"`
				Text string `json:"text"`
			} `json:"textDocument"`
		}
		if json.Unmarshal(params, &p) == nil && p.TextDocument.URI != "" {
			s.setDocument(p.TextDocument.URI, p.TextDocument.Text)
		}
	case "textDocument/didChange":
		var p struct {
			TextDocument   textDocumentIdentifier `json:"textDocument"`
			ContentChanges []struct {
				Text  string          `json:"text"`
				Range json.RawMessage `json:"range"`
			} `json:"contentChanges"`
		}
		if json.Unmarshal(params, &p) == nil && p.TextDocument.URI != "" && len(p.ContentChanges) > 0 {
			// Full sync: the last change holds the whole text.
			s.setDocument(p.TextDocument.URI, p.ContentChanges[len(p.ContentChanges)-1].Text)
		}
	case "textDocument/didClose":
		var p struct {
			TextDocument textDocumentIdentifier `json:"textDocument"`
		}
		if json.Unmarshal(params, &p) == nil && p.TextDocument.URI != "" {
			s.closeDocument(p.TextDocument.URI)
		}
	}
}

func (s *Server) setDocument(uri, text string) {
	doc := newDocument(uri, text)
	s.mu.Lock()
	s.docs[uri] = doc
	s.lastURI = uri
	s.mu.Unlock()
	s.scheduleDiagnostics(uri)
}

func (s *Server) closeDocument(uri string) {
	s.mu.Lock()
	delete(s.docs, uri)
	if t := s.timers[uri]; t != nil {
		t.Stop()
		delete(s.timers, uri)
	}
	s.mu.Unlock()
	_ = s.out.notify("textDocument/publishDiagnostics", map[string]any{"uri": uri, "diagnostics": []any{}})
}

// view is what a request handler works on: one document (nil when it isn't
// open), the cache (nil before the first load) and the settings.
type view struct {
	doc   *document
	cache *Cache
	enc   encoding
	init  initOptions
	dia   dialect.Dialect
}

func (s *Server) view(uri string) view {
	s.mu.Lock()
	defer s.mu.Unlock()
	v := view{doc: s.docs[uri], cache: s.cache, enc: s.enc, init: s.init}
	if s.conn != nil {
		v.dia = s.conn.Dialect
	}
	if v.doc != nil {
		s.lastURI = uri
	}
	return v
}

// load (re)loads the schema in the background; done, when given, gets the
// result. A load started later supersedes a running one: only the latest
// is applied, and every waiter gets its result.
func (s *Server) load(done func(SchemaStatus)) {
	s.mu.Lock()
	if done != nil {
		s.waiters = append(s.waiters, done)
	}
	conn := s.conn
	s.loadGen++
	gen := s.loadGen
	s.status.Status = statusLoading
	s.mu.Unlock()
	if conn == nil || conn.Snapshot == nil {
		s.applyLoad(gen, nil, errors.New("no connection"))
		return
	}
	go func() {
		snap, err := conn.Snapshot(s.ctx)
		s.applyLoad(gen, snap, err)
	}()
}

func (s *Server) applyLoad(gen int, snap *dialect.Snapshot, err error) {
	s.mu.Lock()
	if gen != s.loadGen {
		s.mu.Unlock()
		return
	}
	if err != nil {
		s.status = SchemaStatus{Status: statusError, Error: err.Error()}
		if s.cache != nil {
			s.status.LoadedAt = s.cache.snap.LoadedAt
		}
	} else {
		s.cache = NewCache(snap)
		s.status = SchemaStatus{Status: statusLoaded, LoadedAt: snap.LoadedAt}
		for _, db := range snap.Databases {
			if msg, ok := snap.Errors[db]; ok {
				s.status.Error = msg
				break
			}
		}
	}
	status := s.status
	waiters := s.waiters
	s.waiters = nil
	uris := make([]string, 0, len(s.docs))
	for uri := range s.docs {
		uris = append(uris, uri)
	}
	s.mu.Unlock()

	if s.ctx.Err() != nil {
		return
	}
	for _, w := range waiters {
		w(status)
	}
	_ = s.out.notify("abcql/schemaLoaded", status)
	for _, uri := range uris {
		s.publishDiagnostics(uri)
	}
}

func (s *Server) schemaStatus() SchemaStatus {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.status
}

func itoa(i int) string { return strconv.Itoa(i) }
