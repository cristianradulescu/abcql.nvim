package lsp

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/textproto"
	"strconv"
	"strings"
	"sync"
	"unicode/utf16"
	"unicode/utf8"
)

// message is any JSON-RPC 2.0 message: a request (ID and Method), a
// notification (Method only) or a response (ID with Result or Error).
type message struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      json.RawMessage `json:"id,omitempty"`
	Method  string          `json:"method,omitempty"`
	Params  json.RawMessage `json:"params,omitempty"`
	Result  json.RawMessage `json:"result,omitempty"`
	Error   *rpcError       `json:"error,omitempty"`
}

// rpcError is a JSON-RPC error object.
type rpcError struct {
	Code    int    `json:"code"`
	Message string `json:"message"`
}

func (e *rpcError) Error() string { return e.Message }

// JSON-RPC and LSP error codes.
const (
	codeParseError           = -32700
	codeInvalidRequest       = -32600
	codeMethodNotFound       = -32601
	codeInvalidParams        = -32602
	codeInternalError        = -32603
	codeServerNotInitialized = -32002
)

// readMessage reads one Content-Length framed message.
func readMessage(r *bufio.Reader) (*message, error) {
	tp := textproto.NewReader(r)
	header, err := tp.ReadMIMEHeader()
	if err != nil {
		if errors.Is(err, io.EOF) && len(header) == 0 {
			return nil, io.EOF
		}
		return nil, fmt.Errorf("reading header: %w", err)
	}
	length, err := strconv.Atoi(strings.TrimSpace(header.Get("Content-Length")))
	if err != nil || length < 0 {
		return nil, fmt.Errorf("invalid Content-Length %q", header.Get("Content-Length"))
	}
	body := make([]byte, length)
	if _, err := io.ReadFull(r, body); err != nil {
		return nil, fmt.Errorf("reading body: %w", err)
	}
	var msg message
	if err := json.Unmarshal(body, &msg); err != nil {
		return nil, &rpcError{Code: codeParseError, Message: "invalid JSON: " + err.Error()}
	}
	return &msg, nil
}

// writer writes framed messages; it is safe for concurrent use (diagnostics
// are published from timers, replies from the read loop).
type writer struct {
	mu  sync.Mutex
	out io.Writer
}

func (w *writer) write(msg *message) error {
	msg.JSONRPC = "2.0"
	body, err := json.Marshal(msg)
	if err != nil {
		return err
	}
	w.mu.Lock()
	defer w.mu.Unlock()
	if _, err := fmt.Fprintf(w.out, "Content-Length: %d\r\n\r\n", len(body)); err != nil {
		return err
	}
	_, err = w.out.Write(body)
	return err
}

func (w *writer) reply(id json.RawMessage, result any, rerr *rpcError) error {
	msg := &message{ID: id}
	if rerr != nil {
		msg.Error = rerr
	} else {
		raw, err := json.Marshal(result)
		if err != nil {
			return err
		}
		msg.Result = raw
	}
	return w.write(msg)
}

func (w *writer) notify(method string, params any) error {
	raw, err := json.Marshal(params)
	if err != nil {
		return err
	}
	return w.write(&message{Method: method, Params: raw})
}

// Position is an LSP position: 0-based line and character, the character
// counted in the negotiated position encoding.
type Position struct {
	Line      int `json:"line"`
	Character int `json:"character"`
}

// Range is an LSP range (End exclusive).
type Range struct {
	Start Position `json:"start"`
	End   Position `json:"end"`
}

type textDocumentIdentifier struct {
	URI string `json:"uri"`
}

type textDocumentPositionParams struct {
	TextDocument textDocumentIdentifier `json:"textDocument"`
	Position     Position               `json:"position"`
}

// encoding is the negotiated position encoding.
type encoding string

const (
	utf8Encoding  encoding = "utf-8"
	utf16Encoding encoding = "utf-16"
	utf32Encoding encoding = "utf-32"
)

// chooseEncoding picks utf-8 when the client offers it (Neovim does), else
// the first of the client's encodings this server knows, else utf-16 (the
// LSP default).
func chooseEncoding(offered []string) encoding {
	for _, e := range offered {
		if encoding(e) == utf8Encoding {
			return utf8Encoding
		}
	}
	for _, e := range offered {
		if encoding(e) == utf32Encoding || encoding(e) == utf16Encoding {
			return encoding(e)
		}
	}
	return utf16Encoding
}

// toByte converts a character offset in the encoding to a byte offset into
// line, clamped to the line.
func (e encoding) toByte(line string, character int) int {
	if character <= 0 {
		return 0
	}
	if e == utf8Encoding {
		return min(character, len(line))
	}
	units := 0
	for i, r := range line {
		if units >= character {
			return i
		}
		units += e.width(r)
	}
	return len(line)
}

// fromByte converts a byte offset into line to a character offset in the
// encoding.
func (e encoding) fromByte(line string, col int) int {
	col = max(min(col, len(line)), 0)
	if e == utf8Encoding {
		return col
	}
	units := 0
	for i := 0; i < col; {
		r, size := utf8.DecodeRuneInString(line[i:])
		units += e.width(r)
		i += size
	}
	return units
}

func (e encoding) width(r rune) int {
	if e == utf16Encoding {
		if n := utf16.RuneLen(r); n > 0 {
			return n
		}
	}
	return 1
}
