package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"strings"
	"testing"
)

func TestRunExecInvalidJSON(t *testing.T) {
	in := strings.NewReader("not json")
	var out bytes.Buffer

	code := runExec(in, &out)
	if code != 1 {
		t.Fatalf("exit code = %d, want 1", code)
	}

	var resp Response
	if err := json.Unmarshal(out.Bytes(), &resp); err != nil {
		t.Fatalf("failed to decode response: %v", err)
	}
	if resp.Error == "" {
		t.Fatal("expected an error message, got none")
	}
}

func TestRunExecUnsupportedEngine(t *testing.T) {
	in := strings.NewReader(`{"engine":"postgres","sql":"select 1"}`)
	var out bytes.Buffer

	code := runExec(in, &out)
	if code != 1 {
		t.Fatalf("exit code = %d, want 1", code)
	}

	var resp Response
	if err := json.Unmarshal(out.Bytes(), &resp); err != nil {
		t.Fatalf("failed to decode response: %v", err)
	}
	if !strings.Contains(resp.Error, "postgres") {
		t.Fatalf("error = %q, want it to mention the unsupported engine", resp.Error)
	}
}

func TestRunExecConnectionFailure(t *testing.T) {
	// No server listening on this port: exercises the "backend always emits
	// a single JSON object, even on failure" contract without needing a
	// real MySQL server.
	in := strings.NewReader(`{"host":"127.0.0.1","port":1,"user":"root","database":"x","sql":"select 1","timeout_ms":500}`)
	var out bytes.Buffer

	code := runExec(in, &out)
	if code != 1 {
		t.Fatalf("exit code = %d, want 1", code)
	}

	var resp Response
	if err := json.Unmarshal(out.Bytes(), &resp); err != nil {
		t.Fatalf("failed to decode response: %v", err)
	}
	if resp.Error == "" {
		t.Fatal("expected a connection error, got none")
	}
}

// withCommands replaces the command registry for one test.
func withCommands(t *testing.T, cmds map[string]command) {
	t.Helper()
	saved := commands
	commands = cmds
	t.Cleanup(func() { commands = saved })
}

func TestRunNoArgs(t *testing.T) {
	var out, errOut bytes.Buffer
	if code := run(nil, strings.NewReader(""), &out, &errOut); code != 2 {
		t.Fatalf("exit code = %d, want 2", code)
	}
	if !strings.Contains(errOut.String(), "usage:") {
		t.Fatalf("stderr = %q, want a usage line", errOut.String())
	}
}

func TestRunUnknownCommand(t *testing.T) {
	var out, errOut bytes.Buffer
	if code := run([]string{"nope"}, strings.NewReader(""), &out, &errOut); code != 2 {
		t.Fatalf("exit code = %d, want 2", code)
	}
	if !strings.Contains(errOut.String(), `unknown command "nope"`) {
		t.Fatalf("stderr = %q, want it to name the unknown command", errOut.String())
	}
	if out.Len() != 0 {
		t.Fatalf("stdout = %q, want nothing", out.String())
	}
}

func TestRunVersionPlain(t *testing.T) {
	var out bytes.Buffer
	if code := run([]string{"version"}, strings.NewReader(""), &out, &bytes.Buffer{}); code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}
	if got, want := out.String(), "abcql-backend "+version+"\n"; got != want {
		t.Fatalf("stdout = %q, want %q", got, want)
	}
}

func TestRunVersionJSON(t *testing.T) {
	withCommands(t, map[string]command{
		"zeta":  func(json.RawMessage) (any, error) { return nil, nil },
		"alpha": func(json.RawMessage) (any, error) { return nil, nil },
	})
	var out bytes.Buffer
	if code := run([]string{"version", "--json"}, strings.NewReader(""), &out, &bytes.Buffer{}); code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}

	var info versionInfo
	if err := json.Unmarshal(out.Bytes(), &info); err != nil {
		t.Fatalf("failed to decode %q: %v", out.String(), err)
	}
	if info.Version != version {
		t.Fatalf("version = %q, want %q", info.Version, version)
	}
	want := []string{"alpha", "exec", "lsp", "serve", "version", "zeta"}
	if strings.Join(info.Commands, ",") != strings.Join(want, ",") {
		t.Fatalf("commands = %v, want %v", info.Commands, want)
	}
}

func TestRunRegisteredCommand(t *testing.T) {
	var got json.RawMessage
	withCommands(t, map[string]command{
		"echo": func(raw json.RawMessage) (any, error) {
			got = raw
			return map[string]int{"n": 1}, nil
		},
	})
	var out bytes.Buffer
	code := run([]string{"echo"}, strings.NewReader(`{"a": 1}`), &out, &bytes.Buffer{})
	if code != 0 {
		t.Fatalf("exit code = %d, want 0", code)
	}
	if string(got) != `{"a": 1}` {
		t.Fatalf("command got %q, want the request", got)
	}
	if out.String() != "{\"n\":1}\n" {
		t.Fatalf("stdout = %q, want the encoded response", out.String())
	}
}

func TestRunRegisteredCommandError(t *testing.T) {
	withCommands(t, map[string]command{
		"fail": func(json.RawMessage) (any, error) { return nil, errors.New("boom") },
	})
	var out bytes.Buffer
	if code := run([]string{"fail"}, strings.NewReader(`{}`), &out, &bytes.Buffer{}); code != 1 {
		t.Fatalf("exit code = %d, want 1", code)
	}
	if out.String() != "{\"error\":\"boom\"}\n" {
		t.Fatalf("stdout = %q, want the error object", out.String())
	}
}

func TestRunRegisteredCommandInvalidJSON(t *testing.T) {
	called := false
	withCommands(t, map[string]command{
		"cmd": func(json.RawMessage) (any, error) { called = true; return nil, nil },
	})
	for _, body := range []string{"", "not json", `{"a":1} trailing`} {
		var out bytes.Buffer
		if code := run([]string{"cmd"}, strings.NewReader(body), &out, &bytes.Buffer{}); code != 1 {
			t.Fatalf("%q: exit code = %d, want 1", body, code)
		}
		var resp errorResponse
		if err := json.Unmarshal(out.Bytes(), &resp); err != nil {
			t.Fatalf("%q: failed to decode %q: %v", body, out.String(), err)
		}
		if !strings.HasPrefix(resp.Error, "failed to parse request JSON") {
			t.Fatalf("%q: error = %q, want a parse error", body, resp.Error)
		}
	}
	if called {
		t.Fatal("the command ran on an invalid request")
	}
}
