# M5: Keyring access

## Goal

Look up and store datasource passwords through the backend, which talks to the system keyring
directly, instead of shelling out to `secret-tool` from Lua. Existing keyring entries and config
files keep working unchanged.

## Scope

**In:**

- A new Go package `backend/internal/keyring` and a one-shot command `abcql-backend secret` with ops
  `available`, `lookup` and `store`.
- Linux: the freedesktop Secret Service API over D-Bus (pure Go, `github.com/godbus/dbus/v5`), so
  the backend stays cgo-free.
- *(Optional)* macOS Keychain with `provider = "keychain"`.
- `lua/abcql/secret/init.lua` calls the backend. `secret/linux.lua` is deleted.

**Out:**

- When the password is looked up, and how it is cached: on first use, kept on the adapter, not
  cached on failure, dropped by `:AbcqlDatasourceReload`. This stays in Lua and is unchanged.
- Resolving secrets inside `exec`. This was rejected because one-shot processes can't share a
  cache: every query would hit the keyring and could re-trigger unlock prompts.
- Making the lookup asynchronous. It blocks today (`vim.system():wait()`) and still will. That is
  worth doing separately.

## Current state

- `secret/linux.lua` (94 lines) runs `secret-tool lookup service <s> account <a>` and
  `secret-tool store --label=... service <s> account <a>` (password on stdin), with a 20 s timeout.
  The output loses only one trailing newline.
- `secret/init.lua` accepts only `provider = "secret-tool"` (the default). `health.lua` checks
  that `secret-tool` is executable and validates references.
- Requires the `libsecret-tools` package.

## Design

### Compatibility requirements

- **Same attributes.** Look up and store items with exactly the attributes `service` and `account`,
  as `secret-tool` does, so entries created by earlier releases (or by hand, as the README shows)
  are found. This rules out `zalando/go-keyring`, which uses a `username` attribute and wouldn't
  find existing entries.
- **Same storage target.** Store in the `default` collection alias with the same label format
  (`abcql <account>` unless one is given), replacing an existing item with the same attributes.
- **Locked keyring.** When the collection or item is locked, call `Unlock` and follow the returned
  `Prompt` (wait for its `Completed` signal), as libsecret does. The 20 s timeout covers the whole
  operation. A timeout is reported with today's wording.
- **Encrypted transfer.** Open the session with `dh-ietf1024-sha256-aes128-cbc-pkcs7`, as libsecret
  does, and fall back to `plain` only if the service rejects it.
- **Exact value.** The secret is returned byte for byte, without the newline trimming that only
  existed because of `secret-tool`'s stdout. An empty secret is still an error.
- **Config.** `provider = "secret-tool"` keeps working and means "Secret Service" (the default on
  Linux). With the optional macOS step, `provider = "keychain"` (the default on macOS) is accepted
  too.

### `abcql-backend secret`

- `{"op": "available"}` → `{available, provider, reason}`. For example, false with "no Secret
  Service on the session bus".
- `{"op": "lookup", "service": "...", "account": "..."}` → `{secret}` or `{error}`.
- `{"op": "store", "service": "...", "account": "...", "label": "...", "secret": "..."}` →
  `{ok}` or `{error}`. The secret arrives on stdin only, never in argv.
- macOS, optional: shell out to `/usr/bin/security` in interactive mode (`security -i`, with the
  command written to stdin), so the password never appears in argv.

### Lua

- `secret/init.lua`: `validate` accepts the provider names above. `is_available`, `lookup` and
  `store` call `Backend.call_sync("secret", ...)` with the same timeout. Callers (`Adapter:resolve_password`,
  `config/editor.lua`) don't change.
- `health.lua` reports `secret available` (provider and reason) instead of checking for the
  `secret-tool` executable.

## Steps

1. Create `internal/keyring` (Linux): session negotiation, item search by attributes, unlock and
   prompt handling, `GetSecret`, `CreateItem` with replace. Unit tests use a fake D-Bus Secret
   Service (an in-process `godbus` server on a private bus, or an interface seam). Add a live test
   gated on `ABCQL_TEST_KEYRING=1`.
2. Add the `secret` command.
3. Switch `secret/init.lua` and `health.lua`, and delete `secret/linux.lua` and its spec. Port the
   behaviors that spec checks (timeout wording, empty secret, store over stdin) to Go tests.
4. Manual compatibility check:
   - an entry stored by `secret-tool store` before the switch is found
   - an entry stored by the backend is readable with `secret-tool lookup`
   - a locked keyring prompts once
5. *(Optional)* macOS Keychain provider.
6. Update the README ("Linux Keyring Secrets": no `libsecret-tools` requirement), `AGENTS.md`
   (External Binaries) and `CLAUDE.md`.

## Tests and acceptance

- Go: attribute matching, replace on store, locked flow (with the fake), timeout, empty secret,
  DH session.
- Acceptance: step 4's compatibility check passes on a GNOME Keyring desktop, and `:AbcqlDatasourceAdd`
  with "store in keyring" works without `secret-tool` installed.

## Benefits

- `libsecret-tools` is no longer required.
- Optional macOS Keychain support, which the plugin lacks today.
- About 100 Lua lines removed, and keyring access is tested in Go without stubbing `vim.system`.

## Risks

- Implementing the Secret Service client (DH session, prompts) is real work compared with calling a
  mature CLI. If it turns out costly or fragile (for example with KeePassXC's Secret Service), stop
  after step 1. `secret-tool` works, and this milestone is the easiest one to defer.

## Behavior changes

- `secret-tool` is no longer needed. CHANGELOG *Changed*.
- The macOS Keychain provider, if done. CHANGELOG *Added*.

## Implementation notes

- **Steps 1 to 4 and 6 are done; step 5 (macOS Keychain) is deferred.** It can't be tested on the
  Linux machine this was built on, and `security -i` quoting needs a real Mac to get right.
  `provider = "keychain"` is still refused ("unsupported secret provider").
- **Client.** `backend/internal/keyring` uses `github.com/godbus/dbus/v5` (pure Go). It opens a
  private session-bus connection with `SessionBusPrivateNoAutoStartup`, so it never launches a bus
  (`dbus-launch`) when none is running. `available` is true when `org.freedesktop.secrets` has an
  owner or is activatable.
- **DH session.** The shared secret is left-padded with zeros to the 128 bytes of the prime before
  HKDF, as libsecret's `egg_dh_gen_secret` does. `TestLiveKeyring` checks this against the real
  service: it opens sessions until one has a shared secret with a leading zero byte and reads
  through that session.
- **Trailing newline: deviation from the spec.** The spec said to return the secret byte for byte,
  on the premise that the old trimming only removed a newline `secret-tool` printed. But
  `secret-tool lookup` appends a newline only when stdout is a terminal, so under `vim.system`
  the old code removed a newline that was *stored*, which is what `echo pw | secret-tool store`
  leaves (both checked with `secret-tool`, see below). To keep such entries working (the milestone's goal), `lookup` still drops one trailing
  newline. This happens in `backend/secret.go`; `keyring.Client.Lookup` itself is exact.
- **Timeout.** The backend enforces `timeout_ms` (default 20 s) over the whole operation,
  connecting included. A prompt still open at the deadline is dismissed (`Prompt.Dismiss`), and the
  error reads `keyring lookup timed out after 20s (is the keyring locked, or its unlock prompt
  unanswered?)`: "secret-tool" became "keyring". Lua's process timeout is derived from
  `timeout_ms` (+5 s), so the backend reports first.
- **Store.** Without a `default` alias, the collection is created as libsecret does
  (`CreateCollection` with label "Default keyring" and alias `default`, through its prompt).
  GNOME Keyring adds `xdg:schema = org.freedesktop.Secret.Generic` to items stored without one,
  for libsecret's and ours alike; lookups match on `service` and `account` only.
- **Tests.** `internal/keyring` tests a fake Secret Service exported on a private `dbus-daemon`
  (skipped when `dbus-daemon` isn't installed): attribute matching (including an item with an
  extra `xdg:schema`), replace on store, the locked flow (one prompt), a dismissed prompt, the
  timeout dismissing its prompt, the DH session with the plain fallback, and default collection
  creation. The DH/HKDF/AES pieces have unit tests (RFC 5869 vector, padding). `backend/secret_test.go`
  covers validation, timeout wording, the no-bus `available` answer and the newline rule.
- **Compatibility check (step 4)** on GNOME Keyring with `secret-tool` (libsecret 0.21): an entry
  stored by `secret-tool store` is found by the backend, one stored by the backend is read by
  `secret-tool lookup`, and a backend store over a `secret-tool` entry replaces it (one item left).
  The same check passed with libsecret called through PyGObject. It also confirmed the newline
  rule: `echo "pw" | secret-tool store` stores `pw\n`, and a piped `secret-tool lookup` adds
  nothing. The locked-keyring prompt is checked manually.
- **Lua.** `abcql.secret` gained `validate` and `available` (used by `:checkhealth`, which reports
  "Keyring available (secret-service)" or the reason, on any OS). The editor's menu labels lost
  "(secret-tool)". `secret/linux.lua` and its spec are gone; `tests/abcql/secret/init_spec.lua`
  stubs `Backend.call_sync`.
