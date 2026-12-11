local OLD_SERVERS = {
  "vtsls",
  "eslint",
  "lua_ls",
  "jsonls",
  "yamlls",
  "bashls",
  "codebook",
  "docker_language_server",
  "dockerls",
  "marksman",
}

local function mason_setup(t)
  local captured, handlers = nil, {}
  t.stub(package.loaded, "mason", { setup = function() end })
  t.stub(package.loaded, "mason-lspconfig", {
    setup = function(opts)
      captured = opts
    end,
    get_mappings = function()
      return {
        package_to_lspconfig = {
          vtsls = "vtsls",
          stylua = "stylua",
          ["typescript-language-server"] = "ts_ls",
        },
      }
    end,
  })
  t.stub(package.loaded, "mason-registry", {
    is_installed = function()
      return true
    end,
    on = function(_, event, handler)
      handlers[event] = handler
    end,
  })
  require("settings.lsp.mason").config(nil, {})
  return captured, handlers
end

local PUBLISH = "textDocument/publishDiagnostics"
local PULL = "textDocument/diagnostic"
local REGISTER = "client/registerCapability"
local UNNECESSARY = vim.lsp.protocol.DiagnosticTag.Unnecessary
local HINT = vim.lsp.protocol.DiagnosticSeverity.Hint
local WARNING = vim.lsp.protocol.DiagnosticSeverity.Warning

local function fresh_diagnostics(t)
  t.stub(vim.lsp.config._configs, "*", nil)
  t.stub(vim.lsp.config._configs, "fake_server", nil)
  t.stub(vim.lsp.config._configs, "own_server", nil)
  package.loaded["core.diagnostics"] = nil
  require("core.diagnostics")
end

local function tagged_hint()
  return {
    uri = "file:///fake/a.ts",
    diagnostics = { { severity = HINT, tags = { UNNECESSARY }, message = "unused" } },
  }
end

local function attach_client(t, methods)
  local buf = vim.api.nvim_create_buf(true, false)
  local client = {
    id = 4343,
    name = "fake-client",
    attached_buffers = { [buf] = true },
    supports_method = function(_, method)
      return vim.tbl_contains(methods, method)
    end,
  }
  local real = vim.lsp.get_client_by_id
  t.stub(vim.lsp, "get_client_by_id", function(id)
    if id == client.id then
      return client
    end
    return real(id)
  end)
  local calls = { codelens = 0, inlay_hint = 0 }
  local state = { codelens = false, inlay_hint = false }
  for _, name in ipairs({ "codelens", "inlay_hint" }) do
    t.stub(vim.lsp[name], "enable", function(on)
      calls[name] = calls[name] + 1
      state[name] = on ~= false
    end)
    t.stub(vim.lsp[name], "is_enabled", function()
      return state[name]
    end)
  end
  t.stub(vim.lsp.handlers, REGISTER, function()
    return vim.NIL
  end)
  require("settings.lsp.keymaps").setup()
  vim.api.nvim_exec_autocmds("LspAttach", { buffer = buf, data = { client_id = client.id } })
  local function register()
    local params = { registrations = { { id = "r1", method = "textDocument/rename" } } }
    vim.lsp.handlers[REGISTER](nil, params, { client_id = client.id, method = REGISTER })
  end
  return buf, register, calls, state
end

local function maps(buf, field, value)
  return vim.tbl_filter(function(map)
    return map[field] == value
  end, vim.api.nvim_buf_get_keymap(buf, "n"))
end

local function press(buf, desc)
  local found = maps(buf, "desc", desc)
  assert(#found == 1, "no buffer map " .. desc)
  vim.api.nvim_buf_call(buf, found[1].callback)
end

return {
  {
    "mason-lspconfig enables nothing by itself; vim.lsp.enable owns the server list",
    function(t)
      local opts = mason_setup(t)
      t.eq(opts.automatic_enable, false)
    end,
  },
  {
    "Mason installs the same ten servers, pins and order as before",
    function(t)
      local opts = mason_setup(t)
      local user = require("user.settings")
      t.eq(
        opts.ensure_installed,
        vim.tbl_map(function(name)
          return name .. "@" .. user.mason.servers[name]
        end, OLD_SERVERS)
      )
    end,
  },
  {
    "every Mason server pin belongs to a server of lspconfig.servers",
    function(t)
      local pins = vim.tbl_keys(require("user.settings").mason.servers)
      local servers = vim.list_extend({}, require("settings.lsp.lspconfig").servers)
      table.sort(pins)
      table.sort(servers)
      t.eq(pins, servers)
    end,
  },
  {
    "a listed server Mason installs mid-session is enabled at once, an unlisted one never",
    function(t)
      local enabled = {}
      t.stub(vim.lsp, "enable", function(name)
        enabled[#enabled + 1] = name
      end)
      local _, handlers = mason_setup(t)
      local on_install = handlers["package:install:success"]
      t.ok(on_install ~= nil, "no install handler")
      on_install({ name = "typescript-language-server" })
      on_install({ name = "stylua" })
      on_install({ name = "vtsls" })
      vim.wait(200, function()
        return #enabled > 0
      end, 10)
      t.eq(enabled, { "vtsls" })
    end,
  },
  {
    "gq in a Lua buffer formats through conform, so an attached lua_ls never takes it",
    function(t)
      local buf = t.buffer(t.path("sample.lua"))
      vim.cmd.source(vim.env.TEST_REPO .. "/nvim/after/ftplugin/lua.lua")
      t.eq(vim.bo[buf].formatexpr, "v:lua.require'conform'.formatexpr()")
    end,
  },
  {
    "the severity raise is a handler of vim.lsp.config('*'), not of vim.lsp.handlers",
    function(t)
      local global = vim.lsp.handlers[PUBLISH]
      fresh_diagnostics(t)
      t.eq(vim.lsp.handlers[PUBLISH], global, "global handler untouched")
      local handlers = vim.lsp.config["*"].handlers
      t.ok(type(handlers[PUBLISH]) == "function", "publishDiagnostics")
      t.ok(type(handlers[PULL]) == "function", "textDocument/diagnostic")
      vim.lsp.config("fake_server", { cmd = { "true" } })
      t.eq(
        vim.lsp.config["fake_server"].handlers[PUBLISH],
        handlers[PUBLISH],
        "merged into a server"
      )
      local own = function() end
      vim.lsp.config("own_server", { cmd = { "true" }, handlers = { [PUBLISH] = own } })
      t.eq(vim.lsp.config["own_server"].handlers[PUBLISH], own, "a server's own handler wins")
      t.eq(vim.lsp.config["own_server"].handlers[PULL], handlers[PULL], "the other one stays")
    end,
  },
  {
    "the severity raise works when vim.lsp.handlers has no previous handler",
    function(t)
      t.stub(vim.lsp.handlers, PUBLISH, nil)
      local seen
      t.stub(vim.lsp.diagnostic, "on_publish_diagnostics", function(_, result)
        seen = result
        return "core"
      end)
      fresh_diagnostics(t)
      local result = tagged_hint()
      t.eq(vim.lsp.config["*"].handlers[PUBLISH](nil, result, { client_id = 1 }, {}), "core")
      t.eq(seen.diagnostics[1].severity, WARNING)
    end,
  },
  {
    "codebook's own publishDiagnostics handler still raises through spelling.lua",
    function(t)
      fresh_diagnostics(t)
      local seen
      t.stub(vim.lsp.handlers, PUBLISH, function(_, result)
        seen = result
      end)
      require("settings.lsp.spelling").handler(nil, tagged_hint(), { client_id = 987654 }, {})
      t.eq(seen.diagnostics[1].severity, WARNING)
    end,
  },
  {
    "a dynamic registration keeps the inlay-hint and code-lens toggles where the user left them",
    function(t)
      local buf, register, calls, state = attach_client(
        t,
        { "textDocument/codeLens", "textDocument/inlayHint", "textDocument/rename" }
      )
      t.eq(calls, { codelens = 1, inlay_hint = 1 }, "LspAttach enables both once")
      press(buf, "Toggle code lenses")
      press(buf, "Toggle inlay hints")
      local toggled = vim.deepcopy(state)
      register()
      register()
      t.eq(state, toggled, "toggle state after two registrations")
      t.eq(calls, { codelens = 2, inlay_hint = 2 }, "only the two toggles called enable")
      t.eq(#maps(buf, "desc", "Rename symbol (live preview)"), 2, "the keymap pass ran")
    end,
  },
  {
    "a capability registered later is enabled once, by the registration",
    function(t)
      local methods = { "textDocument/rename" }
      local _, register, calls = attach_client(t, methods)
      t.eq(calls, { codelens = 0, inlay_hint = 0 })
      methods[#methods + 1] = "textDocument/inlayHint"
      register()
      register()
      t.eq(calls, { codelens = 0, inlay_hint = 1 })
    end,
  },
  {
    "every configured server resolves its diagnostic handlers to core's raise, codebook through spelling.lua",
    function(t)
      local real_stdpath = vim.fn.stdpath
      t.stub(vim.fn, "stdpath", function(kind)
        if kind == "config" then
          return vim.env.TEST_REPO .. "/nvim"
        end
        return real_stdpath(kind)
      end)
      t.stub(vim.lsp, "enable", function() end)
      t.stub(vim.lsp.log, "set_level", function() end)
      t.stub(vim.lsp.config, "_configs", {})
      package.loaded["core.diagnostics"] = nil
      local raise = require("core.diagnostics").handlers
      require("settings.lsp.lspconfig").config()
      local own = { codebook = { [PUBLISH] = require("settings.lsp.spelling").handler } }
      for _, name in ipairs(require("settings.lsp.lspconfig").servers) do
        local handlers = vim.lsp.config[name].handlers or {}
        for _, method in ipairs({ PUBLISH, PULL }) do
          local expected = (own[name] or {})[method] or raise[method]
          t.eq(handlers[method], expected, name .. " " .. method)
        end
      end
    end,
  },
  {
    "a detach and a new attach enable the features again; a second client gets its own pass",
    function(t)
      local buf, _, calls = attach_client(t, { "textDocument/inlayHint" })
      press(buf, "Toggle inlay hints")
      t.eq(calls.inlay_hint, 2)
      vim.api.nvim_exec_autocmds("LspDetach", { buffer = buf, data = { client_id = 4343 } })
      vim.api.nvim_exec_autocmds("LspAttach", { buffer = buf, data = { client_id = 4343 } })
      t.eq(calls.inlay_hint, 4, "detach turns hints off, the new attach turns them on")
      local second = vim.deepcopy(vim.lsp.get_client_by_id(4343))
      second.id = 4344
      local lookup = vim.lsp.get_client_by_id
      t.stub(vim.lsp, "get_client_by_id", function(id)
        return id == 4344 and second or lookup(id)
      end)
      vim.api.nvim_exec_autocmds("LspAttach", { buffer = buf, data = { client_id = 4344 } })
      t.eq(calls.inlay_hint, 5)
    end,
  },
}
