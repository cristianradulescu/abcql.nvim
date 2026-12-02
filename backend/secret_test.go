package main

import (
	"bytes"
	"context"
	"errors"
	"strings"
	"testing"

	"github.com/cristianradulescu/abcql-backend/internal/keyring"
)

func runSecretJSON(t *testing.T, request string) (int, string) {
	t.Helper()
	var out bytes.Buffer
	code := run([]string{"secret"}, strings.NewReader(request), &out, &out)
	return code, strings.TrimSpace(out.String())
}

func TestSecretCommandValidates(t *testing.T) {
	connectKeyring = func(context.Context) (*keyring.Client, error) {
		t.Fatal("connected for an invalid request")
		return nil, nil
	}
	defer func() { connectKeyring = keyring.Connect }()

	for request, want := range map[string]string{
		`{"op":"lookup","provider":"keychain","service":"s","account":"a"}`: `{"error":"unsupported secret provider: keychain"}`,
		`{"op":"lookup","account":"a"}`:                                     `{"error":"secret.service is required"}`,
		`{"op":"lookup","service":"s"}`:                                     `{"error":"secret.account is required"}`,
		`{"op":"store","service":"s","account":"a","secret":""}`:            `{"error":"password is empty"}`,
		`{"op":"delete","service":"s","account":"a"}`:                       `{"error":"unknown secret op \"delete\""}`,
	} {
		if code, out := runSecretJSON(t, request); code != 1 || out != want {
			t.Errorf("%s: exit %d: %s", request, code, out)
		}
	}
}

func TestSecretCommandTimeoutWording(t *testing.T) {
	connectKeyring = func(ctx context.Context) (*keyring.Client, error) {
		<-ctx.Done()
		return nil, ctx.Err()
	}
	defer func() { connectKeyring = keyring.Connect }()

	code, out := runSecretJSON(t, `{"op":"lookup","provider":"secret-tool","service":"s","account":"a","timeout_ms":50}`)
	want := `{"error":"keyring lookup timed out after 50ms (is the keyring locked, or its unlock prompt unanswered?)"}`
	if code != 1 || out != want {
		t.Errorf("exit %d: %s", code, out)
	}
	if got := formatTimeout(defaultSecretTimeout); got != "20s" {
		t.Errorf("default timeout reads %q", got)
	}
}

func TestSecretCommandWithoutABus(t *testing.T) {
	connectKeyring = func(context.Context) (*keyring.Client, error) {
		return nil, errors.New("no D-Bus session bus: dbus: couldn't determine address of session bus")
	}
	defer func() { connectKeyring = keyring.Connect }()

	code, out := runSecretJSON(t, `{"op":"available"}`)
	want := `{"available":false,"provider":"secret-service","reason":"no D-Bus session bus: dbus: couldn't determine address of session bus"}`
	if code != 0 || out != want {
		t.Errorf("available: exit %d: %s", code, out)
	}
	if code, out := runSecretJSON(t, `{"op":"lookup","service":"s","account":"a"}`); code != 1 || !strings.Contains(out, "no D-Bus session bus") {
		t.Errorf("lookup: exit %d: %s", code, out)
	}
}

func TestSecretLookupDropsOneTrailingNewline(t *testing.T) {
	for stored, want := range map[string]string{
		"pw":                "pw",
		"  spaced pw \n":    "  spaced pw ",
		"no newline piped ": "no newline piped ",
		"pw\n\n":            "pw\n",
		"multi\nline":       "multi\nline",
	} {
		resp, err := lookupResponse([]byte(stored))
		if err != nil || resp.(secretLookupResponse).Secret != want {
			t.Errorf("%q: got %+v, %v", stored, resp, err)
		}
	}
	for _, stored := range []string{"", "\n"} {
		if _, err := lookupResponse([]byte(stored)); err == nil || err.Error() != "secret lookup returned empty value" {
			t.Errorf("%q: %v", stored, err)
		}
	}
}
