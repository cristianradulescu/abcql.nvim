package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"time"

	"github.com/cristianradulescu/abcql-backend/internal/keyring"
)

// secretRequest is the input of "abcql-backend secret". The secret to store
// arrives here, on stdin, never in argv.
type secretRequest struct {
	// Op is available, lookup or store.
	Op string `json:"op"`
	// Provider is the datasource's secret.provider; "secret-tool" (the
	// default) and "secret-service" both mean the Secret Service.
	Provider  string  `json:"provider"`
	Service   string  `json:"service"`
	Account   string  `json:"account"`
	Label     string  `json:"label"`
	Secret    string  `json:"secret"`
	TimeoutMs flexInt `json:"timeout_ms"`
}

type secretAvailableResponse struct {
	Available bool   `json:"available"`
	Provider  string `json:"provider"`
	Reason    string `json:"reason,omitempty"`
}

type secretLookupResponse struct {
	Secret string `json:"secret"`
}

type secretStoreResponse struct {
	OK bool `json:"ok"`
}

// defaultSecretTimeout bounds a whole keyring operation, unlock prompt
// included.
const defaultSecretTimeout = 20 * time.Second

// connectKeyring is the seam tests replace.
var connectKeyring = keyring.Connect

func init() {
	commands["secret"] = runSecret
}

func runSecret(raw json.RawMessage) (any, error) {
	var req secretRequest
	if err := json.Unmarshal(raw, &req); err != nil {
		return nil, fmt.Errorf("failed to parse request JSON: %w", err)
	}
	switch req.Provider {
	case "", "secret-tool", keyring.Provider:
	default:
		return nil, fmt.Errorf("unsupported secret provider: %s", req.Provider)
	}
	switch req.Op {
	case "available", "lookup", "store":
	default:
		return nil, fmt.Errorf("unknown secret op %q", req.Op)
	}
	if req.Op != "available" {
		if req.Service == "" {
			return nil, errors.New("secret.service is required")
		}
		if req.Account == "" {
			return nil, errors.New("secret.account is required")
		}
	}
	if req.Op == "store" && req.Secret == "" {
		return nil, errors.New("password is empty")
	}

	timeout := defaultSecretTimeout
	if req.TimeoutMs > 0 {
		timeout = time.Duration(req.TimeoutMs) * time.Millisecond
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()

	resp, err := secretOp(ctx, &req)
	if err != nil && errors.Is(err, context.DeadlineExceeded) {
		return nil, fmt.Errorf("keyring %s timed out after %s (is the keyring locked, or its unlock prompt unanswered?)",
			req.Op, formatTimeout(timeout))
	}
	return resp, err
}

// lookupResponse answers a lookup with the stored value minus one trailing
// newline, as abcql.nvim always read it: "echo pw | secret-tool store ..."
// stores "pw\n", and such entries must keep working. Everything else (spaces,
// other newlines) is kept. An empty value is an error.
func lookupResponse(value []byte) (any, error) {
	value = bytes.TrimSuffix(value, []byte("\n"))
	if len(value) == 0 {
		return nil, errors.New("secret lookup returned empty value")
	}
	return secretLookupResponse{Secret: string(value)}, nil
}

// formatTimeout writes whole seconds as "20s" and anything shorter in ms.
func formatTimeout(d time.Duration) string {
	if d >= time.Second && d%time.Second == 0 {
		return fmt.Sprintf("%ds", d/time.Second)
	}
	return fmt.Sprintf("%dms", d/time.Millisecond)
}

func secretOp(ctx context.Context, req *secretRequest) (any, error) {
	client, err := connectKeyring(ctx)
	if err != nil {
		if req.Op == "available" && !errors.Is(err, context.DeadlineExceeded) {
			return secretAvailableResponse{Provider: keyring.Provider, Reason: err.Error()}, nil
		}
		return nil, err
	}
	defer client.Close()

	switch req.Op {
	case "available":
		ok, reason, err := client.Available(ctx)
		if err != nil {
			return nil, err
		}
		return secretAvailableResponse{Available: ok, Provider: keyring.Provider, Reason: reason}, nil
	case "lookup":
		value, err := client.Lookup(ctx, req.Service, req.Account)
		if err != nil {
			return nil, err
		}
		return lookupResponse(value)
	default:
		label := req.Label
		if label == "" {
			label = "abcql " + req.Account
		}
		if err := client.Store(ctx, req.Service, req.Account, label, []byte(req.Secret)); err != nil {
			return nil, err
		}
		return secretStoreResponse{OK: true}, nil
	}
}
