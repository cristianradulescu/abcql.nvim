describe("abcql.backend", function()
  local Backend
  local original_executable
  local original_system
  local original_config
  local original_ensure

  before_each(function()
    package.loaded["abcql.backend"] = nil
    Backend = require("abcql.backend")
    -- The version handshake has its own cases below; elsewhere it would be the first vim.system call.
    original_ensure = Backend.ensure_compatible
    Backend.ensure_compatible = function()
      return true, nil
    end

    original_executable = vim.fn.executable
    original_system = vim.system
    original_config = package.loaded["abcql.config"]
  end)

  after_each(function()
    vim.fn.executable = original_executable
    vim.system = original_system
    package.loaded["abcql.config"] = original_config
  end)

  local function stub_config(backend_opts)
    package.loaded["abcql.config"] = { backend = backend_opts }
  end

  describe("get_path", function()
    it("returns the configured override path when set", function()
      stub_config({ path = "/custom/abcql-backend" })
      assert.are.equal("/custom/abcql-backend", Backend.get_path())
    end)

    it("falls back to the runtime file lookup when unset", function()
      stub_config({ path = nil })
      local original_get_runtime_file = vim.api.nvim_get_runtime_file
      vim.api.nvim_get_runtime_file = function(name, _)
        assert.are.equal("bin/abcql-backend", name)
        return { "/plugin/root/bin/abcql-backend" }
      end

      local path = Backend.get_path()

      vim.api.nvim_get_runtime_file = original_get_runtime_file
      assert.are.equal("/plugin/root/bin/abcql-backend", path)
    end)
  end)

  describe("invoke_sync", function()
    it("errors when the binary is missing", function()
      stub_config({ path = "/nonexistent/abcql-backend" })
      vim.fn.executable = function()
        return 0
      end

      local response, err = Backend.invoke_sync({ sql = "select 1" })

      assert.is_nil(response)
      assert.is_not_nil(err:match("abcql%-backend not found"))
    end)

    it("decodes a successful JSON response", function()
      stub_config({ path = "/usr/local/bin/abcql-backend" })
      vim.fn.executable = function()
        return 1
      end

      vim.system = function(cmd, opts)
        assert.are.same({ "/usr/local/bin/abcql-backend", "exec" }, cmd)
        assert.is_not_nil(opts.stdin:match('"sql":"select 1"'))
        return {
          wait = function()
            return {
              code = 0,
              stdout = '{"query_type":"select","headers":["a"],"rows":[["1"]],"row_count":1}',
              stderr = "",
            }
          end,
        }
      end

      local response, err = Backend.invoke_sync({ sql = "select 1" })

      assert.is_nil(err)
      assert.are.equal("select", response.query_type)
      assert.are.same({ "a" }, response.headers)
      assert.are.same({ { "1" } }, response.rows)
    end)

    it("returns the backend-reported error even on a JSON response", function()
      stub_config({ path = "/usr/local/bin/abcql-backend" })
      vim.fn.executable = function()
        return 1
      end

      vim.system = function(_, _)
        return {
          wait = function()
            return { code = 1, stdout = '{"error":"table does not exist","row_count":0}', stderr = "" }
          end,
        }
      end

      local response, err = Backend.invoke_sync({ sql = "select * from nope" })

      assert.is_nil(response)
      assert.are.equal("table does not exist", err)
    end)

    it("returns a partially failed batch whole, with its results and failed_index", function()
      stub_config({ path = "/usr/local/bin/abcql-backend" })
      vim.fn.executable = function()
        return 1
      end

      vim.system = function(_, _)
        return {
          wait = function()
            return {
              code = 1,
              stdout = '{"results":[{"query_type":"write"}],"error":"boom","failed_index":1}',
              stderr = "",
            }
          end,
        }
      end

      local response, err = Backend.invoke_sync({ statements = { { sql = "a" }, { sql = "b" } } })

      assert.is_nil(err)
      assert.are.equal("boom", response.error)
      assert.are.equal(1, response.failed_index)
      assert.are.equal(1, #response.results)
    end)

    it("allows a timeout for the connection and for every statement of a batch", function()
      stub_config({ path = "/usr/local/bin/abcql-backend" })
      vim.fn.executable = function()
        return 1
      end

      local timeout
      vim.system = function(_, opts)
        timeout = opts.timeout
        return {
          wait = function()
            return { code = 0, stdout = '{"results":[]}', stderr = "" }
          end,
        }
      end

      Backend.invoke_sync({ timeout_ms = 1000, statements = { { sql = "a" }, { sql = "b" } } })

      assert.are.equal(3 * 1000 + 5000, timeout)
    end)

    it("falls back to stderr when stdout is not valid JSON", function()
      stub_config({ path = "/usr/local/bin/abcql-backend" })
      vim.fn.executable = function()
        return 1
      end

      vim.system = function(_, _)
        return {
          wait = function()
            return { code = 1, stdout = "", stderr = "segmentation fault" }
          end,
        }
      end

      local response, err = Backend.invoke_sync({ sql = "select 1" })

      assert.is_nil(response)
      assert.are.equal("segmentation fault", err)
    end)
  end)

  describe("invoke", function()
    it("decodes a successful JSON response asynchronously", function()
      stub_config({ path = "/usr/local/bin/abcql-backend" })
      vim.fn.executable = function()
        return 1
      end

      vim.system = function(cmd, opts, on_exit)
        assert.are.same({ "/usr/local/bin/abcql-backend", "exec" }, cmd)
        on_exit({
          code = 0,
          stdout = '{"query_type":"write","headers":[],"rows":[],"row_count":0,"affected_rows":2}',
          stderr = "",
        })
      end

      -- vim.schedule runs synchronously enough in headless tests for this assertion
      local done = false
      Backend.invoke({ sql = "update t set x=1" }, function(response, err)
        assert.is_nil(err)
        assert.are.equal("write", response.query_type)
        assert.are.equal(2, response.affected_rows)
        done = true
      end)

      vim.wait(100, function()
        return done
      end)
      assert.is_true(done)
    end)
  end)
  describe("call", function()
    it("runs the named subcommand with the request on stdin", function()
      stub_config({ path = "/usr/local/bin/abcql-backend" })
      vim.fn.executable = function()
        return 1
      end

      local checked
      Backend.ensure_compatible = function(command)
        checked = command
        return true, nil
      end
      vim.system = function(cmd, opts)
        assert.are.same({ "/usr/local/bin/abcql-backend", "analyze" }, cmd)
        assert.are.same({ sql = "select 1" }, vim.json.decode(opts.stdin))
        assert.are.equal(1234, opts.timeout)
        return {
          wait = function()
            return { code = 0, stdout = '{"statements":[]}', stderr = "" }
          end,
        }
      end

      local response, err = Backend.call_sync("analyze", { sql = "select 1" }, 1234)

      assert.is_nil(err)
      assert.are.same({ statements = {} }, response)
      assert.are.equal("analyze", checked)
    end)

    it("does not spawn the command when the backend is incompatible", function()
      stub_config({ path = "/usr/local/bin/abcql-backend" })
      vim.fn.executable = function()
        return 1
      end
      Backend.ensure_compatible = function()
        return false, "stale"
      end
      vim.system = function()
        error("must not spawn")
      end

      local async_err
      Backend.call("exec", { sql = "select 1" }, function(_, err)
        async_err = err
      end)
      local response, err = Backend.call_sync("exec", { sql = "select 1" })

      assert.is_nil(response)
      assert.are.equal("stale", err)
      assert.are.equal("stale", async_err)
    end)
  end)

  describe("ensure_compatible", function()
    local version = require("abcql.version")
    local spawned
    local original_notify

    before_each(function()
      Backend.ensure_compatible = original_ensure
      stub_config({ path = "/usr/local/bin/abcql-backend" })
      vim.fn.executable = function()
        return 1
      end
      spawned = {}
      original_notify = vim.notify
    end)

    after_each(function()
      vim.notify = original_notify
    end)

    --- Stub vim.system: `version --json` answers with `version_result`, `exec` succeeds.
    local function stub_backend(version_result)
      vim.system = function(cmd, _, on_exit)
        table.insert(spawned, cmd[2])
        local result = cmd[2] == "version" and version_result
          or { code = 0, stdout = '{"query_type":"select","headers":[],"rows":[]}', stderr = "" }
        if on_exit then
          on_exit(result)
          return {}
        end
        return {
          wait = function()
            assert.are.same({ "/usr/local/bin/abcql-backend", cmd[2] }, { cmd[1], cmd[2] })
            return result
          end,
        }
      end
    end

    local function version_json(v, commands)
      return { code = 0, stdout = vim.json.encode({ version = v, commands = commands }), stderr = "" }
    end

    it("accepts a backend of the plugin's version that has the command", function()
      stub_backend(version_json(version, { "exec", "serve", "version" }))

      local response, err = Backend.invoke_sync({ sql = "select 1" })

      assert.is_nil(err)
      assert.are.equal("select", response.query_type)
      assert.are.same({ "version", "exec" }, spawned)
    end)

    it("fails every call with one rebuild message on a version mismatch, checking once", function()
      stub_backend(version_json("0.9.0", { "exec", "serve", "version" }))
      local expected =
        string.format('abcql-backend is 0.9.0, abcql.nvim is %s: run "make build" in the plugin directory', version)

      local _, err1 = Backend.invoke_sync({ sql = "select 1" })
      local _, err2 = Backend.call_sync("analyze", { sql = "select 1" })
      local async_err
      Backend.invoke({ sql = "select 1" }, function(_, err)
        async_err = err
      end)
      local _, serve_err = Backend.command_path("serve")

      assert.are.equal(expected, err1)
      assert.are.equal(expected, err2)
      assert.are.equal(expected, async_err)
      assert.are.equal(expected, serve_err)
      assert.are.same({ "version" }, spawned)
    end)

    it("fails a command the backend does not have", function()
      stub_backend(version_json(version, { "exec", "serve", "version" }))

      local _, err = Backend.call_sync("analyze", {})
      local ok = Backend.ensure_compatible("exec")

      assert.are.equal(
        string.format(
          'abcql-backend %s has no "analyze" command, abcql.nvim is %s: run "make build" in the plugin directory',
          version,
          version
        ),
        err
      )
      assert.is_true(ok)
    end)

    it("reads the plain version line of a binary without --json", function()
      stub_backend({ code = 0, stdout = "abcql-backend 0.9.0\n", stderr = "" })

      local ok, err = Backend.ensure_compatible("exec")

      assert.is_false(ok)
      assert.is_not_nil(err:find("abcql-backend is 0.9.0", 1, true))
    end)

    it("knows only exec, serve and version for a same-version binary without --json", function()
      stub_backend({ code = 0, stdout = "abcql-backend " .. version .. "\n", stderr = "" })

      assert.is_true((Backend.ensure_compatible("exec")))
      assert.is_true((Backend.ensure_compatible("serve")))
      assert.is_false((Backend.ensure_compatible("analyze")))
    end)

    it("accepts a dev build with a one-time notice", function()
      local notices = {}
      vim.notify = function(msg)
        table.insert(notices, msg)
      end
      stub_backend(version_json("dev", { "exec", "serve", "version" }))

      assert.is_true((Backend.ensure_compatible("exec")))
      assert.is_true((Backend.ensure_compatible("exec")))
      vim.wait(100, function()
        return #notices > 0
      end)

      assert.are.equal(1, #notices)
      assert.is_not_nil(notices[1]:find("dev build", 1, true))
      assert.are.same({ "version" }, spawned)
    end)

    it("reports a binary that fails to run", function()
      stub_backend({ code = 139, stdout = "", stderr = "segmentation fault" })

      local ok, err = Backend.ensure_compatible("exec")

      assert.is_false(ok)
      assert.is_not_nil(err:find("segmentation fault", 1, true))
      assert.is_not_nil(err:find("make build", 1, true))
    end)

    it("does not cache a missing binary", function()
      vim.fn.executable = function()
        return 0
      end
      local ok, err = Backend.ensure_compatible("exec")
      assert.is_false(ok)
      assert.is_not_nil(err:match("abcql%-backend not found"))

      vim.fn.executable = function()
        return 1
      end
      stub_backend(version_json(version, { "exec" }))
      assert.is_true((Backend.ensure_compatible("exec")))
    end)
  end)
end)
