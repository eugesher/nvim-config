local function auto(values)
  values = values or {}
  for key, value in pairs(values) do
    if type(value) == "table" then
      values[key] = auto(value)
    end
  end
  return setmetatable(values, {
    __index = function(tbl, key)
      local value = auto()
      rawset(tbl, key, value)
      return value
    end,
  })
end

local OLD_IGNORED = { "node_modules", ".git", "dist", "coverage", ".turbo" }

local function captured_adapters(t)
  local seen = {}
  for _, name in ipairs({ "neotest-jest", "neotest-vitest" }) do
    t.stub(package.loaded, name, function(opts)
      seen[name] = opts
      return {}
    end)
  end
  require("settings.test.neotest").opts()
  return seen
end

local function node_configurations(t)
  local dap = {
    set_log_level = function() end,
    run = function() end,
    adapters = {},
    configurations = {},
    defaults = { fallback = {} },
    listeners = {},
  }
  for _, phase in ipairs({ "before", "after" }) do
    dap.listeners[phase] = setmetatable({}, {
      __index = function(tbl, key)
        tbl[key] = {}
        return tbl[key]
      end,
    })
  end
  t.stub(package.loaded, "dap", dap)
  t.stub(vim, "notify", function() end)
  t.stub(vim.fn, "sign_define", function() end)
  require("settings.dap.dap").config()
  return dap.configurations.typescript
end

local function by_name(configurations, prefix)
  for _, config in ipairs(configurations) do
    if vim.startswith(config.name, prefix) then
      return config
    end
  end
end

return {
  {
    "neo-tree hides the directories of editor.ignored_dirs, the same as before",
    function(t)
      t.eq(require("user.settings").editor.ignored_dirs, OLD_IGNORED)
      local opts = require("settings.explorer.neotree").opts()
      t.eq(opts.filesystem.filtered_items.hide_by_name, OLD_IGNORED)
    end,
  },
  {
    "oil always hides .git and node_modules only",
    function(t)
      local hidden = require("settings.explorer.oil").opts.view_options.is_always_hidden
      t.eq(hidden(".git"), true)
      t.eq(hidden("node_modules"), true)
      for _, name in ipairs({ "dist", "coverage", ".turbo", "src", ".env" }) do
        t.eq(hidden(name), false, name)
      end
    end,
  },
  {
    "vitest skips every ignored directory and the commands come from user.test",
    function(t)
      local seen = captured_adapters(t)
      t.eq(seen["neotest-jest"].jestCommand, "npx --no jest")
      t.eq(seen["neotest-vitest"].vitestCommand, "npx --no vitest")
      local filter = seen["neotest-vitest"].filter_dir
      for _, name in ipairs(OLD_IGNORED) do
        t.eq(filter(name), false, name)
      end
      t.eq(filter("src"), true)
    end,
  },
  {
    "the Docker attach and the Nest launch read user.debug, values unchanged",
    function(t)
      local configurations = node_configurations(t)
      t.ok(configurations, "no typescript configurations")
      local docker = by_name(configurations, "Attach: port")
      t.eq(docker.name, "Attach: port 9229 (Docker)")
      t.eq(docker.port, 9229)
      t.eq(docker.remoteRoot, "/usr/src/app")
      local nest = by_name(configurations, "Launch: nest")
      t.eq(nest.name, "Launch: nest start:debug")
      t.eq(nest.runtimeArgs, { "run", "start:debug" })
    end,
  },
  {
    "fzf-lua's fd and rg skip every directory of editor.ignored_dirs",
    function(t)
      t.stub(package.loaded, "fzf-lua.actions", auto())
      t.stub(package.loaded, "trouble.sources.fzf", auto())
      local opts = require("settings.finder.fzf").opts()
      for _, name in ipairs(OLD_IGNORED) do
        t.ok(opts.files.cmd:find("--exclude '" .. name .. "'", 1, true), name)
        t.ok(opts.grep.rg_opts:find("-g '!" .. name .. "'", 1, true), name)
      end
      t.ok(vim.endswith(opts.grep.rg_opts, " -e"))
    end,
  },
}
