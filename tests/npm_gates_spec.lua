local function lua_files(dir)
  return vim.fs.find(function(name)
    return name:match("%.lua$") ~= nil
  end, { path = dir, type = "file", limit = math.huge })
end

local function coverage_runs(t, write, loaded)
  local dir = t.project("coverage", { ["package.json"] = "{}" })
  vim.fn.chdir(dir)
  t.stub(package.loaded, "coverage", {
    load_lcov = function(path)
      loaded[#loaded + 1] = path
    end,
  })
  local runs = {}
  local system = vim.system
  t.stub(vim, "system", function(cmd, opts, on_exit)
    if cmd[1] ~= "npm" then
      return system(cmd, opts, on_exit)
    end
    runs[#runs + 1] = cmd
    write(opts.cwd)
    on_exit({ code = 1, signal = 0, stdout = "", stderr = "boom" })
    return {}
  end)
  require("settings.test.coverage").init()
  return runs
end

return {
  {
    "core.trust exports the one npm parent list",
    function(t)
      t.eq(require("core.trust").npm_parents, { "package.json", ".npmrc", "node_modules" })
    end,
  },
  {
    "dap, neotest and coverage read core.trust's npm parent list, no copy of their own",
    function(t)
      local root = vim.env.TEST_REPO .. "/nvim"
      local copies = {}
      for _, path in ipairs(lua_files(root)) do
        if
          not vim.endswith(path, "/lua/core/trust.lua")
          and t.read(path):find('"package.json", ".npmrc", "node_modules"', 1, true)
        then
          copies[#copies + 1] = vim.fs.relpath(root, path)
        end
      end
      t.eq(copies, {})
      for _, name in ipairs({
        "settings/dap/dap",
        "settings/test/neotest",
        "settings/test/coverage",
      }) do
        local text = t.read(root .. "/lua/" .. name .. ".lua")
        t.ok(text:find("trust.npm_parents", 1, true) ~= nil, name)
      end
    end,
  },
  {
    "a prettierd below the trust root but outside its node_modules is never used",
    function(t)
      local root = t.project("prettierd", {
        ["package.json"] = "{}",
        ["src/a.ts"] = "x",
      })
      t.git(root, "init", "-q")
      t.write(vim.fs.joinpath(root, "src/node_modules/.bin/prettierd"), "#!/bin/sh\n", "755")
      package.loaded.conform = {
        list_formatters = function()
          return {}
        end,
      }
      local m = require("settings.formatting.conform")
      local buf = t.buffer(vim.fs.joinpath(root, "src/a.ts"))
      t.eq(require("core.trust").root(buf), root, "trust root")
      t.eq(m.opts.formatters.prettierd.command(nil, { buf = buf }), "prettierd")
      local bin =
        t.write(vim.fs.joinpath(root, "node_modules/.bin/prettierd"), "#!/bin/sh\n", "755")
      t.eq(m.opts.formatters.prettierd.command(nil, { buf = buf }), bin, "the root's own binary")
    end,
  },
  {
    ":CoverageRun in an untrusted project runs nothing",
    function(t)
      local runs = coverage_runs(t, function() end, {})
      t.ui(2)
      vim.cmd("CoverageRun")
      t.eq(#runs, 0)
      t.ok(t.noted("is not trusted"), vim.inspect(t.notes()))
    end,
  },
  {
    "a failed run that leaves the old report loads nothing",
    function(t)
      local loaded = {}
      local runs = coverage_runs(t, function() end, loaded)
      t.write(vim.fs.joinpath(vim.fn.getcwd(), "coverage/lcov.info"), "TN:old\n")
      t.ui(1)
      vim.cmd("CoverageRun")
      t.wait(function()
        return t.noted("wrote no new")
      end)
      t.eq(#runs, 1)
      t.ok(t.noted("exit 1"), vim.inspect(t.notes()))
      t.eq(#loaded, 0)
    end,
  },
  {
    "a failed run that wrote a new report shows it with a warning",
    function(t)
      local loaded = {}
      local runs = coverage_runs(t, function(cwd)
        t.write(vim.fs.joinpath(cwd, "coverage/lcov.info"), "TN:new\n")
      end, loaded)
      t.ui(1)
      vim.cmd("CoverageRun")
      t.wait(function()
        return #loaded > 0
      end)
      t.eq(#runs, 1)
      t.ok(t.noted("exited 1; showing the report it wrote"), vim.inspect(t.notes()))
    end,
  },
}
