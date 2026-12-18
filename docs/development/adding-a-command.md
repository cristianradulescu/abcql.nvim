# Adding a backend command

A one-shot subcommand takes one JSON request on stdin and returns one JSON object on stdout.

## Go

1. Put the logic in a package under `backend/internal/` (it must not touch stdin or stdout).
2. In `package main`, add a file (say `foo.go`) that decodes the request and calls the package:

   ```go
   func init() {
       commands["foo"] = runFoo
   }

   func runFoo(raw json.RawMessage) (any, error) {
       var req fooRequest
       if err := json.Unmarshal(raw, &req); err != nil {
           return nil, err
       }
       return foo.Do(req)
   }
   ```

   `analyze.go`, `schema.go`, `export.go` and `secret.go` follow this pattern.

   `runCommand` handles the I/O. An error becomes `{"error": "..."}` with exit status 1.
3. The command now appears in `version --json`'s `commands`, which is how the Lua handshake knows
   the binary supports it.
4. Add Go tests.

## Lua

```lua
local Backend = require("abcql.backend")

-- async: returns the vim.system handle (handle:kill() cancels)
Backend.call("foo", request, function(response, err) ... end, timeout_ms)

-- sync (blocking)
local response, err = Backend.call_sync("foo", request, timeout_ms)
```

`timeout_ms` is the process timeout: `nil` derives one from `request.timeout_ms`, and `false` (async only) sets none, for a command that bounds each of its steps itself. `Backend.command_path(command)` runs the version handshake before the first spawn. A binary
without the command fails the call with the "run make build" message.

In specs, stub `vim.system` and `Backend.ensure_compatible`.

## Checklist

- Document the command in [Backend CLI & protocol](/reference/backend-protocol) and the README's
  Backend section.
- The CLI and its protocol are public interface: changing an existing request or response shape
  incompatibly is a major release.
