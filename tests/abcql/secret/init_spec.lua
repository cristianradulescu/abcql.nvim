describe("abcql.secret", function()
  local Secret
  local Backend
  local original_call_sync
  local calls
  local answer

  before_each(function()
    package.loaded["abcql.secret"] = nil
    Secret = require("abcql.secret")
    Backend = require("abcql.backend")
    original_call_sync = Backend.call_sync
    calls = {}
    answer = function()
      return nil, "no answer stubbed"
    end
    Backend.call_sync = function(command, request, timeout_ms)
      table.insert(calls, { command = command, request = vim.deepcopy(request), timeout_ms = timeout_ms })
      return answer(request)
    end
  end)

  after_each(function()
    Backend.call_sync = original_call_sync
  end)

  local ref = { service = "abcql", account = "prod-db-password" }

  it("looks a secret up through the backend, bounded by TIMEOUT_MS", function()
    answer = function()
      return { secret = "  spaced pw \n" }
    end

    local secret, err = Secret.lookup(ref)

    assert.is_nil(err)
    -- as the backend answers: no trimming in Lua
    assert.are.equal("  spaced pw \n", secret)
    assert.are.equal(1, #calls)
    assert.are.equal("secret", calls[1].command)
    assert.are.same({
      op = "lookup",
      service = "abcql",
      account = "prod-db-password",
      timeout_ms = Secret.TIMEOUT_MS,
    }, calls[1].request)
    -- the process timeout is derived from timeout_ms, so the backend reports its own timeout first
    assert.is_nil(calls[1].timeout_ms)
  end)

  it("passes the provider through and returns the backend's error", function()
    answer = function()
      return nil, "keyring lookup timed out after 20s (is the keyring locked, or its unlock prompt unanswered?)"
    end

    local secret, err = Secret.lookup({ provider = "secret-tool", service = "abcql", account = "x" })

    assert.is_nil(secret)
    assert.is_not_nil(err:find("timed out after 20s", 1, true))
    assert.are.equal("secret-tool", calls[1].request.provider)
  end)

  it("treats an empty secret as an error", function()
    answer = function()
      return { secret = "" }
    end
    local secret, err = Secret.lookup(ref)
    assert.is_nil(secret)
    assert.are.equal("secret lookup returned empty value", err)
  end)

  it("validates the reference without calling the backend", function()
    local cases = {
      { "nope", "invalid secret reference" },
      { { provider = "keychain", service = "s", account = "a" }, "unsupported secret provider: keychain" },
      { { account = "a" }, "secret.service is required" },
      { { service = "s", account = "" }, "secret.account is required" },
    }
    for _, case in ipairs(cases) do
      local secret, err = Secret.lookup(case[1])
      assert.is_nil(secret)
      assert.are.equal(case[2], err)
    end
    assert.is_nil(Secret.validate({ provider = "secret-service", service = "s", account = "a" }))

    local ok, err = Secret.store(ref, "")
    assert.is_false(ok)
    assert.are.equal("password is empty", err)
    assert.are.equal(0, #calls)
  end)

  it("stores the password in the request body (stdin), never in argv", function()
    answer = function()
      return { ok = true }
    end

    local ok, err = Secret.store(ref, "s3cret")

    assert.is_true(ok, err)
    assert.are.same({
      op = "store",
      service = "abcql",
      account = "prod-db-password",
      secret = "s3cret",
      timeout_ms = Secret.TIMEOUT_MS,
    }, calls[1].request)
  end)

  it("returns the error when storing fails", function()
    answer = function()
      return nil, "storing the secret failed: no keyring daemon"
    end
    local ok, err = Secret.store(ref, "pw")
    assert.is_false(ok)
    assert.are.equal("storing the secret failed: no keyring daemon", err)
  end)

  it("reports availability with the provider and the reason", function()
    answer = function()
      return { available = false, provider = "secret-service", reason = "no Secret Service on the session bus" }
    end
    local available, provider, reason = Secret.available()
    assert.is_false(available)
    assert.are.equal("secret-service", provider)
    assert.are.equal("no Secret Service on the session bus", reason)
    assert.is_false(Secret.is_available())

    answer = function()
      return { available = true, provider = "secret-service" }
    end
    assert.is_true(Secret.is_available())

    -- no backend binary: unavailable, with its error as the reason
    answer = function()
      return nil, "abcql-backend binary not found"
    end
    available, provider, reason = Secret.available()
    assert.is_false(available)
    assert.is_nil(provider)
    assert.are.equal("abcql-backend binary not found", reason)
  end)
end)
