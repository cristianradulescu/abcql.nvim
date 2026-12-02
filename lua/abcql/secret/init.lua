--- Keyring access through `abcql-backend secret`, which talks to the freedesktop Secret Service
--- (GNOME Keyring, KDE Wallet, KeePassXC, ...) over D-Bus. Items are identified by the attributes
--- `service` and `account`, as `secret-tool` stores them, so entries made by either are found.
local M = {}

--- How long a keyring operation may take, unlock prompt included. It blocks the editor, and a
--- locked keyring may be waiting on an unlock prompt (or never answer at all). The backend enforces
--- it (and dismisses an unanswered prompt); the process gets a few more seconds to report it.
M.TIMEOUT_MS = 20000

--- Accepted `secret.provider` values: both mean the Secret Service. "secret-tool" (the default)
--- is the name earlier releases used, when lookups went through that CLI.
local PROVIDERS = { ["secret-tool"] = true, ["secret-service"] = true }

--- Validate a secret reference
--- @param ref table
--- @return string|nil err
function M.validate(ref)
  if type(ref) ~= "table" then
    return "invalid secret reference"
  end

  local provider = ref.provider or "secret-tool"
  if not PROVIDERS[provider] then
    return "unsupported secret provider: " .. tostring(provider)
  end

  if type(ref.service) ~= "string" or ref.service == "" then
    return "secret.service is required"
  end

  if type(ref.account) ~= "string" or ref.account == "" then
    return "secret.account is required"
  end

  return nil
end

--- Run one `secret` op in the backend
--- @param request table
--- @return table|nil response
--- @return string|nil err
local function call(request)
  request.timeout_ms = M.TIMEOUT_MS
  return require("abcql.backend").call_sync("secret", request)
end

--- Whether a keyring is reachable, which one, and why not
--- @return boolean available
--- @return string|nil provider
--- @return string|nil reason Why it isn't available
function M.available()
  local response, err = call({ op = "available" })
  if not response then
    return false, nil, err
  end
  local reason = response.reason
  if reason == vim.NIL or reason == "" then
    reason = nil
  end
  return response.available == true, response.provider, reason
end

--- Whether a keyring is reachable on this machine
--- @return boolean
function M.is_available()
  return (M.available())
end

--- Look up the password of a secret reference
--- @param ref abcql.SecretRef
--- @return string|nil secret Exactly as stored
--- @return string|nil err
function M.lookup(ref)
  local err = M.validate(ref)
  if err then
    return nil, err
  end

  local response, call_err = call({
    op = "lookup",
    provider = ref.provider,
    service = ref.service,
    account = ref.account,
  })
  if not response then
    return nil, call_err
  end
  if type(response.secret) ~= "string" or response.secret == "" then
    return nil, "secret lookup returned empty value"
  end
  return response.secret, nil
end

--- Store a password under a secret reference, replacing an existing one. The password goes to the
--- backend on stdin, never on its command line.
--- @param ref abcql.SecretRef
--- @param password string
--- @return boolean ok
--- @return string|nil err
function M.store(ref, password)
  local err = M.validate(ref)
  if err then
    return false, err
  end
  if type(password) ~= "string" or password == "" then
    return false, "password is empty"
  end

  local response, call_err = call({
    op = "store",
    provider = ref.provider,
    service = ref.service,
    account = ref.account,
    secret = password,
  })
  if not response then
    return false, call_err
  end
  return true, nil
end

return M
