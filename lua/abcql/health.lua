local M = {}

local health = vim.health

--- Checks that abcql-backend runs and was built from the same release as the Lua side (both are
--- versioned by lua/abcql/version.lua; `make build` stamps it into the binary).
function M.check_backend_binary()
  local ok_backend, Backend = pcall(require, "abcql.backend")
  if not ok_backend then
    health.error("Failed to load abcql.backend: " .. tostring(Backend))
    return
  end

  local path = Backend.get_path()
  if not path or vim.fn.executable(path) ~= 1 then
    health.error("abcql-backend binary not found" .. (path and (" at: " .. path) or ""), {
      "Run `make build` in the abcql.nvim plugin directory to compile it (requires Go).",
      'lazy.nvim users: add build = "make build" to the plugin spec to build it automatically.',
    })
    return
  end

  local result = vim.system({ path, "version" }, { text = true }):wait()
  if result.code ~= 0 then
    health.error("abcql-backend at " .. path .. " did not run successfully", {
      tostring(result.stderr),
    })
    return
  end

  local plugin_version = require("abcql.version")
  local output = vim.trim(result.stdout or "")
  local backend_version = output:match("^abcql%-backend%s+(%S+)$") or output
  if backend_version == plugin_version then
    health.ok(string.format("abcql-backend %s is available and matches abcql.nvim %s", backend_version, plugin_version))
  else
    health.warn(
      string.format("abcql-backend version (%s) does not match abcql.nvim (%s)", backend_version, plugin_version),
      {
        "Rebuild it with `make build` in the abcql.nvim plugin directory: the Lua side and the backend share a protocol and must come from the same release.",
        "A binary built with plain `go build` reports `dev`.",
      }
    )
  end
end

local function check_core_dependencies()
  health.start("Core dependencies")

  M.check_backend_binary()

  -- language.add returns nil (rather than raising) on some versions when there is no parser
  local has_ts_sql = false
  if vim.treesitter and vim.treesitter.language and vim.treesitter.language.add then
    local loaded, added = pcall(vim.treesitter.language.add, "sql")
    has_ts_sql = loaded and added and true or false
  end
  if has_ts_sql then
    health.ok("tree-sitter sql parser found (used for statement boundaries when it parses cleanly)")
  else
    health.info("tree-sitter sql parser not installed (optional; the built-in scanner splits statements)")
  end
end

local function load_datasources_for_health()
  local ok_loader, loader = pcall(require, "abcql.config.loader")
  if not ok_loader then
    health.error("Failed to load abcql config loader: " .. tostring(loader))
    return {}
  end

  local loaded = {}

  local ok_config, config = pcall(require, "abcql.config")
  if ok_config and config.get_loaded_datasources then
    loaded = config.get_loaded_datasources()
  end

  if vim.tbl_isempty(loaded) then
    local ok, result = pcall(loader.load_all_datasources, nil)
    if ok and type(result) == "table" then
      loaded = result
    else
      health.error("Failed to load datasource config", {
        tostring(result),
      })
      loaded = {}
    end
  end

  return loaded
end

local function validate_secret_ref(name, secret)
  if type(secret) ~= "table" then
    health.error(string.format("%s: secret config must be a table", name))
    return false
  end

  local err = require("abcql.secret").validate(secret)
  if err then
    health.error(string.format("%s: %s", name, err), {
      'provider is optional: "secret-tool" (the default) and "secret-service" both mean the Secret Service.',
    })
    return false
  end

  return true
end

local function check_datasource_configs(datasources)
  health.start("Datasource configuration")

  if vim.tbl_isempty(datasources) then
    health.warn("No datasources configured", {
      "Create .abcql.lua in your project or ~/.config/nvim/abcql/datasources.lua",
      "Use :AbcqlConfigInit to scaffold a config file.",
    })
    return {}
  end

  local names = vim.tbl_keys(datasources)
  table.sort(names)

  local secret_backed = {}

  for _, name in ipairs(names) do
    local ds = datasources[name]
    local has_dsn = type(ds) == "table" and type(ds.dsn) == "string" and ds.dsn ~= ""
    if not has_dsn then
      health.error(string.format("%s: missing or invalid dsn", name))
    else
      local source = ds.source or "unknown"
      health.ok(string.format("%s: datasource loaded (%s)", name, source))
    end

    if type(ds) == "table" and ds.secret ~= nil then
      table.insert(secret_backed, { name = name, ref = ds.secret })
    end
  end

  return secret_backed
end

local function check_secret_datasources(secret_backed)
  health.start("Keyring secrets")

  if #secret_backed == 0 then
    health.info("No keyring-backed datasources configured")
    return
  end

  local ok_secret, secret = pcall(require, "abcql.secret")
  if not ok_secret then
    health.error("Failed to load secret resolution module", { tostring(secret) })
    return
  end

  local available, provider, reason = secret.available()
  if not available then
    health.error("No keyring available" .. (reason and (": " .. reason) or ""), {
      "Keyring-backed datasource secrets need a Secret Service on the D-Bus session bus",
      "(GNOME Keyring, KDE Wallet, KeePassXC with Secret Service integration, ...).",
    })
    return
  end

  health.ok(string.format("Keyring available (%s)", provider or "secret-service"))

  for _, item in ipairs(secret_backed) do
    if validate_secret_ref(item.name, item.ref) then
      local value, err = secret.lookup(item.ref)
      if value then
        health.ok(string.format("%s: keyring secret lookup succeeded", item.name))
      else
        health.warn(string.format("%s: keyring secret lookup failed", item.name), {
          tostring(err),
          "Store it with :AbcqlDatasourceUpdate, or with: " .. string.format(
            "secret-tool store --label='abcql %s password' service %s account %s",
            item.name,
            item.ref.service,
            item.ref.account
          ),
        })
      end
    end
  end
end

function M.check()
  check_core_dependencies()
  local datasources = load_datasources_for_health()
  local secret_backed = check_datasource_configs(datasources)
  check_secret_datasources(secret_backed)
end

return M
