local ALLOW, DENY = 1, 2

local function tsserver_project(t, name)
  return t.project(name or "p", {
    ["package.json"] = "{}",
    ["node_modules/typescript/lib/tsserver.js"] = "",
    ["src/a.ts"] = "",
  })
end

local function vtsls_init(root)
  local vtsls = require("settings.lsp.servers.vtsls")
  local config = { root_dir = root, settings = { vtsls = { autoUseWorkspaceTsdk = "unset" } } }
  vtsls.config.before_init({}, config)
  return config.settings.vtsls.autoUseWorkspaceTsdk
end

local function eslint_project(t, name)
  return t.project(name or "p", {
    ["package.json"] = "{}",
    ["eslint.config.js"] = "",
    ["node_modules/eslint/package.json"] = "{}",
    ["src/a.ts"] = "",
  })
end

local function lspconfig_root(t, root)
  local file = t.write(
    t.path("lsp/eslint.lua"),
    ("return { root_dir = function(_, on_dir) on_dir(%q) end }"):format(root)
  )
  local real = vim.api.nvim_get_runtime_file
  t.stub(vim.api, "nvim_get_runtime_file", function(name, all)
    if name == "lsp/eslint.lua" then
      return { file }
    end
    return real(name, all)
  end)
end

local function eslint_root_dir(t, root)
  local eslint = require("settings.lsp.servers.eslint")
  local buf = t.buffer(vim.fs.joinpath(root, "src/a.ts"))
  local got = {}
  eslint.config.root_dir(buf, function(dir)
    got[#got + 1] = dir
  end)
  t.wait(function()
    return #got > 0
  end, 300)
  return got, eslint
end

local function conform(t, formatters)
  package.loaded.conform = {
    list_formatters = function()
      return vim.tbl_map(function(name)
        return { name = name }
      end, formatters)
    end,
  }
  return require("settings.formatting.conform")
end

local function sha256(path)
  return vim.fn.sha256(table.concat(vim.fn.readfile(path, "b"), "\n"))
end

return {
  {
    "RULE-015 vtsls takes the workspace TypeScript in an allowed root",
    function(t)
      local root = tsserver_project(t)
      t.ui(ALLOW)
      t.eq(vtsls_init(root), true)
    end,
  },
  {
    "RULE-015 vtsls keeps its bundled TypeScript when the root is denied",
    function(t)
      local root = tsserver_project(t)
      t.ui(DENY)
      t.eq(vtsls_init(root), false)
    end,
  },
  {
    "RULE-015 vtsls keeps its bundled TypeScript without node_modules/typescript",
    function(t)
      local root = t.project("p", { ["package.json"] = "{}" })
      local asked = t.ui(ALLOW)
      t.eq(vtsls_init(root), false)
      t.eq(#asked, 0, "no prompt without a workspace tsserver")
      t.eq(vtsls_init(nil), false)
    end,
  },
  {
    "RULE-015 vtsls never takes the workspace TypeScript headless",
    function(t)
      local root = tsserver_project(t)
      t.eq(vtsls_init(root), false)
    end,
  },
  {
    "RULE-016 eslint attaches in an allowed root with its own eslint",
    function(t)
      local root = eslint_project(t)
      lspconfig_root(t, root)
      t.ui(ALLOW)
      local got = eslint_root_dir(t, root)
      t.eq(got, { root })
    end,
  },
  {
    "RULE-016 eslint stays off in a denied root",
    function(t)
      local root = eslint_project(t)
      lspconfig_root(t, root)
      t.ui(DENY)
      t.eq(eslint_root_dir(t, root), {})
    end,
  },
  {
    "RULE-016 eslint stays off without node_modules/eslint/package.json",
    function(t)
      local root = t.project("p", { ["package.json"] = "{}", ["src/a.ts"] = "" })
      lspconfig_root(t, root)
      local asked = t.ui(ALLOW)
      t.eq(eslint_root_dir(t, root), {})
      t.eq(#asked, 0)
    end,
  },
  {
    "RULE-016 eslint needs every parent with an eslint config or package.json",
    function(t)
      t.write(t.path("mono/package.json"), "{}")
      local root = eslint_project(t, "mono/apps/api")
      lspconfig_root(t, root)
      t.ui({ DENY, ALLOW })
      t.eq(eslint_root_dir(t, root), {})
      t.eq(t.store()[t.path("mono")].decision, "deny")
    end,
  },
  {
    "RULE-016 a changed fingerprint drops validating messages and restarts eslint",
    function(t)
      local root = eslint_project(t)
      lspconfig_root(t, root)
      t.ui(ALLOW)
      local _, eslint = eslint_root_dir(t, root)
      local sent = {}
      local client = {
        root_dir = root,
        notify = function(_, method)
          sent[#sent + 1] = method
          return true
        end,
        request = function(_, method)
          sent[#sent + 1] = method
          return true
        end,
      }
      eslint.config.on_init(client)
      t.eq(client:notify("textDocument/didChange", {}), true)
      local enabled = {}
      t.stub(vim.lsp, "enable", function(name, on)
        enabled[#enabled + 1] = { name, on }
      end)
      t.write(vim.fs.joinpath(root, "eslint.config.js"), "export default []")
      t.eq(client:notify("textDocument/didChange", {}), false)
      t.eq(client:request("workspace/executeCommand", {}), false)
      t.eq(client:notify("$/cancelRequest", {}), true, "non-validating passes")
      t.wait(function()
        return #enabled == 2
      end)
      t.eq(sent, { "textDocument/didChange", "$/cancelRequest" })
      t.eq(enabled, { { "eslint", false }, { "eslint" } })
    end,
  },
  {
    "RULE-017 format on save runs prettier only in an allowed root",
    function(t)
      local root = t.project("p", { ["package.json"] = "{}", ["src/a.ts"] = "x" })
      local m = conform(t, { "prettierd", "prettier" })
      local buf = t.buffer(vim.fs.joinpath(root, "src/a.ts"))
      t.ui(DENY)
      t.eq(m.opts.format_on_save(buf), nil, "denied")
      package.loaded["core.trust"] = nil
      vim.fn.delete(vim.fs.joinpath(vim.fn.stdpath("state"), "myconfig", "trust.json"))
      m = conform(t, { "prettierd", "prettier" })
      t.ui(ALLOW)
      t.eq(m.opts.format_on_save(buf), {}, "allowed")
    end,
  },
  {
    "RULE-017 a parent with a prettier config must be allowed too",
    function(t)
      t.write(t.path("mono/.prettierrc"), "{}")
      local root = t.project("mono/apps/api", { ["package.json"] = "{}", ["src/a.ts"] = "x" })
      local m = conform(t, { "prettier" })
      local buf = t.buffer(vim.fs.joinpath(root, "src/a.ts"))
      t.ui({ DENY, ALLOW })
      t.eq(m.opts.format_on_save(buf), nil)
    end,
  },
  {
    "RULE-017 a buffer without prettier formats without asking",
    function(t)
      local file = t.write(t.path("p/init.lua"), "x")
      local m = conform(t, { "stylua" })
      local buf = t.buffer(file)
      local asked = t.ui(DENY)
      t.eq(m.opts.format_on_save(buf), {})
      t.eq(#asked, 0)
    end,
  },
  {
    "RULE-017 prettier without a root is refused, <leader>cf says why",
    function(t)
      local file = t.write(t.path("loose/a.ts"), "x")
      local m = conform(t, { "prettier" })
      t.buffer(file)
      t.ui(ALLOW)
      t.eq(m.opts.format_on_save(0), nil)
      local formatted = false
      package.loaded.conform.format = function()
        formatted = true
      end
      local key = vim.iter(m.keys):find(function(spec)
        return spec[1] == "<leader>cf"
      end)
      key[2]()
      t.eq(formatted, false)
      t.ok(t.noted("Format skipped"), vim.inspect(t.notes()))
    end,
  },
  {
    "RULE-020 kulala-core is used only when its SHA-256 matches the pin",
    function(t)
      local core = vim.fs.joinpath(vim.fn.stdpath("data"), "kulala.nvim", "bin", "kulala-core")
      t.write(core, "binary", "755")
      local user = require("user.settings")
      t.stub(user.http, "kulala_core_sha256", sha256(core))
      t.eq(require("settings.http.kulala").opts().kulala_core.path, core)
      package.loaded["settings.http.kulala"] = nil
      package.loaded["core.pin"] = nil
      t.write(core, "tampered", "755")
      local path = require("settings.http.kulala").opts().kulala_core.path
      t.neq(path, core)
      t.ok(path:match("/false$"), path)
      t.ok(t.noted("does not match http.kulala_core_sha256"), vim.inspect(t.notes()))
    end,
  },
  {
    "RULE-020 a missing kulala-core is refused the same way",
    function(t)
      local path = require("settings.http.kulala").opts().kulala_core.path
      t.ok(path:match("/false$"), path)
    end,
  },
  {
    "RULE-020 the pin check is cached by stat and survives a reload",
    function(t)
      local core = t.write(t.path("bin/core"), "binary", "755")
      local pin = require("core.pin")
      t.eq(pin.matches(core, sha256(core), "test-core"), true)
      local calls = 0
      local system = vim.system
      t.stub(vim, "system", function(...)
        calls = calls + 1
        return system(...)
      end)
      package.loaded["core.pin"] = nil
      t.eq(require("core.pin").matches(core, sha256(core), "test-core"), true)
      t.eq(calls, 0, "cached result must not run sha256sum")
      t.eq(require("core.pin").matches(core, ("0"):rep(64), "test-core"), false)
      t.eq(require("core.pin").matches(t.path("bin"), sha256(core), "test-core"), false)
    end,
  },
  {
    "RULE-020 kulala requests ask about the .http file's directory",
    function(t)
      local dir = t.project("api", { ["a.http"] = "GET x", ["http-client.env.json"] = "{}" })
      local ran = 0
      package.loaded["kulala.ui"] = {
        open = function()
          ran = ran + 1
        end,
        open_all = function() end,
        replay = function() end,
      }
      package.loaded.kulala = { setup = function() end }
      require("settings.http.kulala").config(nil, {})
      t.buffer(vim.fs.joinpath(dir, "a.http"))
      local asked = t.ui({ DENY })
      require("kulala.ui").open()
      t.eq({ ran, #asked }, { 0, 1 })
      t.ok(t.store()["kulala:" .. dir], "decision stored under kulala:<dir>")
      t.ok(t.noted("not run"), vim.inspect(t.notes()))
    end,
  },
  {
    "RULE-002 every git Neovim starts runs with core.fsmonitor=false",
    function(t)
      local root = t.project("p")
      t.git(root, "init", "-q")
      t.git(root, "config", "--local", "core.fsmonitor", "true")
      for _, key in ipairs({ "GIT_CONFIG_COUNT", "GIT_CONFIG_KEY_0", "GIT_CONFIG_VALUE_0" }) do
        t.setenv(key, nil)
      end
      dofile(vim.fs.joinpath(vim.env.TEST_REPO, "nvim/lua/core/env.lua"))
      t.eq(vim.trim(t.git(root, "config", "core.fsmonitor")), "false")
      dofile(vim.fs.joinpath(vim.env.TEST_REPO, "nvim/lua/core/env.lua"))
      t.eq(vim.env.GIT_CONFIG_COUNT, "1", "loading twice adds nothing")
    end,
  },
  {
    "RULE-002 existing GIT_CONFIG_* entries are kept",
    function(t)
      t.setenv("GIT_CONFIG_COUNT", "1")
      t.setenv("GIT_CONFIG_KEY_0", "user.name")
      t.setenv("GIT_CONFIG_VALUE_0", "x")
      t.setenv("GIT_CONFIG_KEY_1", nil)
      t.setenv("GIT_CONFIG_VALUE_1", nil)
      dofile(vim.fs.joinpath(vim.env.TEST_REPO, "nvim/lua/core/env.lua"))
      t.eq(
        { vim.env.GIT_CONFIG_COUNT, vim.env.GIT_CONFIG_KEY_1, vim.env.GIT_CONFIG_VALUE_1 },
        { "2", "core.fsmonitor", "false" }
      )
      t.eq(vim.env.GIT_CONFIG_KEY_0, "user.name")
    end,
  },
  {
    "RULE-034 codebook gets no root and no fallback for a buffer named like a URL",
    function(t)
      local root = t.project("cb", { [".codebook/words.toml"] = "" })
      vim.fn.chdir(root)
      local codebook = require("settings.lsp.servers.codebook")
      local function root_of(name)
        vim.cmd.enew()
        vim.api.nvim_buf_set_name(0, name)
        local got = {}
        codebook.config.root_dir(0, function(dir)
          got[#got + 1] = dir or false
        end)
        return got
      end
      t.eq(root_of("foo://bar/x.md"), {})
      t.eq(root_of(vim.fs.joinpath(root, "x.md")), { root })
      t.eq(codebook.config.root_markers, {})
    end,
  },
  {
    "RULE-020 kulala refuses a .http buffer named like a URL",
    function(t)
      local root = t.project("http", { ["api.http"] = "GET http://localhost\n" })
      vim.fn.chdir(root)
      local asked = t.ui(1)
      local ran = 0
      package.loaded["kulala.ui"] = {
        open = function()
          ran = ran + 1
        end,
        open_all = function() end,
        replay = function() end,
      }
      package.loaded.kulala = { setup = function() end }
      require("settings.http.kulala").config(nil, {})
      vim.cmd.enew()
      vim.api.nvim_buf_set_name(0, "foo://a/../../evil/x.http")
      require("kulala.ui").open()
      t.eq({ ran, #asked }, { 0, 0 })
      vim.api.nvim_buf_set_name(0, vim.fs.joinpath(root, "api.http"))
      require("kulala.ui").open()
      t.eq({ ran, #asked }, { 1, 1 })
      vim.cmd.enew()
      vim.api.nvim_buf_set_name(0, "kulala://scratchpad")
      require("kulala.ui").open()
      t.eq({ ran, #asked }, { 2, 1 })
      vim.fn.mkdir(vim.fs.joinpath(root, "kulala:"), "p")
      require("kulala.ui").open()
      t.eq({ ran, #asked }, { 2, 1 })
    end,
  },
  {
    "RULE-020 files that hold secrets keep no undo history on disk",
    function(t)
      require("core.autocmds")
      local dir = t.project("secrets")
      vim.o.undofile = true
      for _, name in ipairs({
        ".env",
        ".ENV",
        "prod.env",
        "http-client.private.env.json",
        "id_rsa",
        "id_dsa",
        "credentials",
        "secrets.yaml",
      }) do
        vim.cmd.edit(vim.fn.fnameescape(vim.fs.joinpath(dir, name)))
        t.eq(vim.bo.undofile, false, name)
      end
      vim.cmd.edit(vim.fn.fnameescape(vim.fs.joinpath(dir, "a.ts")))
      t.eq(vim.bo.undofile, true)
      vim.cmd("silent saveas " .. vim.fn.fnameescape(vim.fs.joinpath(dir, "sub/.env")))
      t.eq(vim.bo.undofile, false, ":saveas .env")
      vim.cmd("silent file " .. vim.fn.fnameescape(vim.fs.joinpath(dir, "b.ts")))
      t.eq(vim.bo.undofile, false, ":file b.ts after .env")
      vim.cmd.edit(vim.fn.fnameescape(vim.fs.joinpath(dir, "b2.ts")))
      t.eq(vim.bo.undofile, true, "another buffer")
      vim.cmd.edit(vim.fn.fnameescape(vim.fs.joinpath(dir, ".env")))
      vim.cmd("silent write " .. vim.fn.fnameescape(vim.fs.joinpath(dir, "copy.txt")))
      t.eq(vim.bo.undofile, false, ":write copy.txt from a .env buffer")
      vim.cmd.enew()
      vim.cmd("silent write " .. vim.fn.fnameescape(vim.fs.joinpath(dir, "x.env")))
      t.eq(vim.bo.undofile, false, ":write x.env from an unnamed buffer")
      t.stub(require("user.settings").editor, "no_undo_files", {})
      vim.cmd.edit(vim.fn.fnameescape(vim.fs.joinpath(dir, "c.ts")))
      t.eq(vim.bo.undofile, true, "an empty list")
      vim.cmd("silent! %bwipeout!")
      vim.o.undofile = false
    end,
  },
  {
    "RULE-020 a copy saved from a file that holds secrets writes no undo file",
    function(t)
      package.loaded["core.autocmds"] = nil
      require("core.autocmds")
      local undodir = vim.o.undodir
      vim.o.undofile = true
      vim.o.undodir = t.path("undo")
      vim.fn.mkdir(vim.o.undodir, "p")
      local dir = t.project("copy", { [".env"] = "OLD_UNDO_SECRET=1\n" })
      vim.cmd.edit(vim.fn.fnameescape(vim.fs.joinpath(dir, ".env")))
      vim.api.nvim_buf_set_lines(0, 0, -1, false, { "NEW_UNDO_SECRET=2" })
      vim.cmd("silent saveas " .. vim.fn.fnameescape(vim.fs.joinpath(dir, "plain.txt")))
      t.eq(vim.bo.undofile, false, ":saveas plain.txt")
      vim.api.nvim_buf_set_lines(0, 0, -1, false, { "harmless" })
      vim.cmd("silent write")
      vim.cmd("silent file " .. vim.fn.fnameescape(vim.fs.joinpath(dir, "other.txt")))
      vim.cmd("silent write")
      vim.cmd("silent edit!")
      vim.cmd("silent write")
      t.eq(vim.fn.readdir(vim.o.undodir), {}, "undo files")
      vim.cmd("silent! %bwipeout!")
      vim.o.undodir = undodir
      vim.o.undofile = false
    end,
  },
  {
    "RULE-020 a modeline in a file that holds secrets cannot turn the undo file on",
    function(t)
      package.loaded["core.autocmds"] = nil
      require("core.autocmds")
      local undodir, modeline = vim.o.undodir, vim.o.modeline
      vim.o.undofile = true
      vim.o.modeline = true
      vim.o.undodir = t.path("undo")
      vim.fn.mkdir(vim.o.undodir, "p")
      local dir = t.project("modeline", {
        [".env"] = "MODELINE_SECRET=1\n# vim: set undofile:\n",
        ["plain.txt"] = "plain\n# vim: set noundofile:\n",
      })
      vim.cmd.edit(vim.fn.fnameescape(vim.fs.joinpath(dir, ".env")))
      t.eq(vim.bo.undofile, false, "after loading")
      vim.api.nvim_buf_set_lines(0, 0, 1, false, { "MODELINE_SECRET=2" })
      vim.cmd("silent noautocmd write")
      vim.cmd("silent edit!")
      t.eq(vim.bo.undofile, false, "after :edit!")
      vim.api.nvim_buf_set_lines(0, 0, 1, false, { "MODELINE_SECRET=3" })
      vim.cmd("silent noautocmd write")
      t.eq(vim.fn.readdir(vim.o.undodir), {}, "undo files")
      vim.cmd.edit(vim.fn.fnameescape(vim.fs.joinpath(dir, "plain.txt")))
      t.eq(vim.bo.undofile, false, "a modeline in a plain file still applies")
      vim.cmd("silent! %bwipeout!")
      vim.o.undodir, vim.o.modeline = undodir, modeline
      vim.o.undofile = false
    end,
  },
  {
    "RULE-020 a link to a file that holds secrets counts as that file",
    function(t)
      local shada_option = vim.o.shada
      package.loaded["core.autocmds"] = nil
      require("core.autocmds")
      vim.o.undofile = true
      local dir = t.project("links", { [".env"] = "LINKED_SECRET=1\n" })
      local function link(target, name)
        local path = vim.fs.joinpath(dir, name)
        assert(vim.uv.fs_symlink(target, path))
        return vim.fn.fnameescape(path)
      end
      vim.cmd.edit(link(".env", "settings.conf"))
      t.eq(vim.bo.undofile, false, "a link to .env")
      vim.cmd.edit(link("chain.conf", "outer.conf"))
      t.eq(vim.bo.undofile, true, "a dangling link to a plain name")
      vim.cmd.edit(link("missing.pem", "new.conf"))
      t.eq(vim.bo.undofile, false, "a dangling link to a secret name")
      vim.cmd.edit(link("settings.conf", "chain.conf"))
      t.eq(vim.bo.undofile, false, "a chain of links to .env")
      vim.cmd.edit(vim.fn.fnameescape(vim.fs.joinpath(dir, "plain.ts")))
      t.eq(vim.bo.undofile, true, "a plain file")
      vim.cmd("silent! %bwipeout!")
      package.loaded["core.autocmds"] = nil
      require("core.autocmds")
      vim.cmd.edit(vim.fn.fnameescape(vim.fs.joinpath(dir, "plain.ts")))
      vim.cmd("read " .. link(".env", "read.conf"))
      vim.cmd('normal! G"lyy')
      vim.api.nvim_exec_autocmds("VimLeavePre", {})
      local shada = t.path("main.shada")
      vim.cmd("wshada! " .. vim.fn.fnameescape(shada))
      t.ok(not vim.fn.readblob(shada):find("LINKED_SECRET", 1, true), "read through a link")
      vim.cmd("silent! %bwipeout!")
      vim.o.shada = shada_option
      vim.o.undofile = false
    end,
  },
  {
    "RULE-025 the terminal title shows a folder name escaped",
    function(t)
      local dir = t.project("p\a\27]52;c;eA==\aq")
      vim.fn.chdir(dir)
      local title = vim.api.nvim_eval_statusline(require("user.settings").ui.title, {}).str
      t.ok(not title:find("[%z\1-\31]"), vim.inspect(title))
      t.ok(title:find("p^G^[]52;c;eA==^Gq", 1, true), vim.inspect(title))
    end,
  },
  {
    "RULE-020 a session that opened a file holding secrets writes no registers or histories",
    function(t)
      local shada_option = vim.o.shada
      package.loaded["core.autocmds"] = nil
      require("core.autocmds")
      local dir = t.project("shada")
      vim.cmd.edit(vim.fn.fnameescape(vim.fs.joinpath(dir, ".env")))
      vim.api.nvim_buf_set_lines(0, 0, -1, false, { "TOKEN=YANKED", "OLD_SECRET" })
      vim.cmd('normal! yy"ayy')
      vim.api.nvim_feedkeys("/OLD_SECRET\r", "xt", false)
      vim.api.nvim_feedkeys(":exe '%s/OLD_SECRET/NEW_SECRET/e'\r", "xt", false)
      vim.api.nvim_feedkeys("qqiMACRO_SECRET\27q", "xt", false)
      vim.api.nvim_feedkeys(':let @x = "LET_SECRET"\r', "xt", false)
      vim.api.nvim_feedkeys(":call input('> ')\rINPUT_SECRET\r", "xt", false)
      vim.api.nvim_feedkeys('i\18="EXPR_SECRET"\r\27', "xt", false)
      vim.g.GLOBAL_SECRET = "GLOBAL_VALUE"
      vim.api.nvim_exec_autocmds("VimLeavePre", {})
      local shada = t.path("main.shada")
      vim.cmd("wshada! " .. vim.fn.fnameescape(shada))
      local written = vim.fn.readblob(shada)
      for _, secret in ipairs({
        "TOKEN=YANKED",
        "OLD_SECRET",
        "NEW_SECRET",
        "MACRO_SECRET",
        "LET_SECRET",
        "INPUT_SECRET",
        "EXPR_SECRET",
        "GLOBAL_VALUE",
      }) do
        t.ok(not written:find(secret, 1, true), secret)
      end
      vim.cmd("silent! %bwipeout!")
      vim.g.GLOBAL_SECRET = nil
      vim.o.shada = shada_option
    end,
  },
  {
    "RULE-020 reading a file that holds secrets into another buffer counts too",
    function(t)
      local shada_option = vim.o.shada
      package.loaded["core.autocmds"] = nil
      require("core.autocmds")
      local dir = t.project("shada3", { [".env"] = "READ_SECRET=1\n" })
      vim.cmd.edit(vim.fn.fnameescape(vim.fs.joinpath(dir, "plain.ts")))
      vim.cmd("read " .. vim.fn.fnameescape(vim.fs.joinpath(dir, ".env")))
      vim.cmd('normal! G"ryy')
      vim.api.nvim_exec_autocmds("VimLeavePre", {})
      local shada = t.path("main.shada")
      vim.cmd("wshada! " .. vim.fn.fnameescape(shada))
      t.ok(not vim.fn.readblob(shada):find("READ_SECRET", 1, true), "read text kept")
      vim.cmd("silent! %bwipeout!")
      vim.o.shada = shada_option
    end,
  },
  {
    "RULE-020 a session without such a file keeps its registers and histories",
    function(t)
      local shada_option = vim.o.shada
      package.loaded["core.autocmds"] = nil
      require("core.autocmds")
      local dir = t.project("shada2")
      vim.cmd.edit(vim.fn.fnameescape(vim.fs.joinpath(dir, "plain.ts")))
      vim.api.nvim_buf_set_lines(0, 0, -1, false, { "KEEP_PLAIN" })
      vim.cmd('normal! "byy')
      vim.api.nvim_feedkeys("/KEEP_PLAIN\r", "xt", false)
      vim.api.nvim_exec_autocmds("VimLeavePre", {})
      local shada = t.path("main.shada")
      vim.cmd("wshada! " .. vim.fn.fnameescape(shada))
      local written = vim.fn.readblob(shada)
      t.eq(vim.o.shada, shada_option)
      t.ok(select(2, written:gsub("KEEP_PLAIN", "")) >= 2, "register and search kept")
      vim.cmd("silent! %bwipeout!")
    end,
  },
  {
    "RULE-020 a saved session holds no terminal buffer",
    function(t)
      require("core.options")
      vim.cmd.terminal("true")
      local session = t.path("session.vim")
      vim.cmd("mksession! " .. vim.fn.fnameescape(session))
      t.ok(not vim.fn.readblob(session):find("term://", 1, true), "term:// in the session")
      vim.cmd("silent! %bwipeout!")
    end,
  },
  {
    "RULE-025 :CoverageRun shows a folder name escaped",
    function(t)
      local dir = t.project("cov\nfake")
      vim.fn.chdir(dir)
      require("settings.test.coverage").init()
      vim.cmd("CoverageRun")
      t.ok(t.noted("no package%.json in .*cov%^@fake"), vim.inspect(t.notes()))
    end,
  },
}
