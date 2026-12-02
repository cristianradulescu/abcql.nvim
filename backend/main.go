// Command abcql-backend executes a single SQL query against a database and
// prints a JSON result. It is designed to be used both by abcql.nvim (spawned
// as a one-shot subprocess per query) and standalone from a shell:
//
//	echo '{"engine":"mysql","host":"127.0.0.1","port":3306,"user":"root",
//	       "database":"shop","sql":"select 1"}' | abcql-backend exec
//	echo '{"engine":"sqlite","database":"/path/to/app.db",
//	       "sql":"select 1"}' | abcql-backend exec
//
// A request with a "statements" array of {"sql", "max_rows"} runs them in
// order on one connection and answers with a "results" array.
//
// "abcql-backend serve" keeps one connection open for a whole session; see
// session.go. "abcql-backend lsp" is the SQL language server (LSP over
// stdio); see lsp.go.
//
// Other one-shot commands are registered in the commands map: each reads one
// JSON request from stdin and writes one JSON object to stdout, {"error": ...}
// with exit status 1 on failure. "abcql-backend version --json" lists them.
package main

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"sort"
	"strings"
)

// version is overridable at build time via -ldflags "-X main.version=...".
var version = "dev"

// command is a one-shot subcommand: it gets the raw JSON request read from
// stdin and returns the value to encode as the response, or an error that is
// reported as {"error": ...}.
type command func(raw json.RawMessage) (any, error)

// commands holds the one-shot subcommands added on top of exec, serve and
// version. A new subcommand registers itself here.
var commands = map[string]command{}

// builtinCommands are dispatched explicitly by run, outside the registry.
var builtinCommands = []string{"exec", "lsp", "serve", "version"}

func main() {
	os.Exit(run(os.Args[1:], os.Stdin, os.Stdout, os.Stderr))
}

// run dispatches one invocation and returns the process exit code.
func run(args []string, in io.Reader, out, errOut io.Writer) int {
	if len(args) < 1 {
		fmt.Fprintf(errOut, "usage: abcql-backend <%s>\n", strings.Join(commandNames(), "|"))
		return 2
	}

	switch args[0] {
	case "version":
		return runVersion(args[1:], out)
	case "exec":
		return runExec(in, out)
	case "serve":
		return runServe(in, out, openSession)
	case "lsp":
		return runLSP(in, out)
	}

	if cmd, ok := commands[args[0]]; ok {
		return runCommand(cmd, in, out)
	}
	fmt.Fprintf(errOut, "unknown command %q\n", args[0])
	return 2
}

// commandNames lists every subcommand, sorted.
func commandNames() []string {
	names := append([]string{}, builtinCommands...)
	for name := range commands {
		names = append(names, name)
	}
	sort.Strings(names)
	return names
}

// versionInfo is the output of "version --json", which abcql.nvim reads to
// check that the binary matches the plugin and has the commands it needs.
type versionInfo struct {
	Version  string   `json:"version"`
	Commands []string `json:"commands"`
}

// runVersion prints "abcql-backend <version>" (the format :checkhealth
// parses), or the versionInfo JSON with --json.
func runVersion(args []string, out io.Writer) int {
	if len(args) > 0 && args[0] == "--json" {
		writeJSON(out, versionInfo{Version: version, Commands: commandNames()})
		return 0
	}
	fmt.Fprintln(out, "abcql-backend "+version)
	return 0
}

// errorResponse is what a one-shot command writes when it fails.
type errorResponse struct {
	Error string `json:"error"`
}

// readRequest reads all of in as one JSON value.
func readRequest(in io.Reader) (json.RawMessage, error) {
	body, err := io.ReadAll(in)
	if err != nil {
		return nil, fmt.Errorf("failed to read request: %w", err)
	}
	var raw json.RawMessage
	if err := json.Unmarshal(body, &raw); err != nil {
		return nil, fmt.Errorf("failed to parse request JSON: %w", err)
	}
	return raw, nil
}

// runCommand runs a registered one-shot command with the request read from
// in and writes its response (or {"error": ...}) to out.
func runCommand(cmd command, in io.Reader, out io.Writer) int {
	raw, err := readRequest(in)
	if err != nil {
		writeJSON(out, errorResponse{Error: err.Error()})
		return 1
	}
	resp, err := cmd(raw)
	if err != nil {
		writeJSON(out, errorResponse{Error: err.Error()})
		return 1
	}
	writeJSON(out, resp)
	return 0
}

// runExec reads a Request from in, executes it, and writes a Response to
// out. It returns the process exit code (0 on success, 1 on failure) instead
// of calling os.Exit itself, so it can be exercised from tests.
func runExec(in io.Reader, out io.Writer) int {
	raw, err := readRequest(in)
	if err != nil {
		writeResponse(out, &Response{Error: err.Error()})
		return 1
	}

	var req Request
	if err := json.Unmarshal(raw, &req); err != nil {
		writeResponse(out, &Response{Error: "failed to parse request JSON: " + err.Error()})
		return 1
	}

	resp, err := execRequest(&req)
	if err != nil {
		writeResponse(out, &Response{Error: err.Error()})
		return 1
	}

	writeResponse(out, resp)
	if resp.Error != "" {
		// A batch that failed part-way still carries its earlier results.
		return 1
	}
	return 0
}

func writeResponse(out io.Writer, resp *Response) {
	writeJSON(out, resp)
}

// writeJSON encodes v as one line of JSON.
func writeJSON(out io.Writer, v any) {
	enc := json.NewEncoder(out)
	if err := enc.Encode(v); err != nil {
		// Last resort: nothing more we can do if even the error can't be
		// marshaled.
		fmt.Fprintln(os.Stderr, "abcql-backend: failed to encode response:", err)
	}
}
