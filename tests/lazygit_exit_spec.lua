local function lazygit_run(t)
  local root = t.project("lgrepo", { ["src/a.ts"] = "a\nb\nc\n" })
  t.git(root, "init", "-q")
  vim.fn.chdir(root)
  t.ui(2)
  local runs = {}
  local executable = vim.fn.executable
  t.stub(vim.fn, "executable", function(name)
    return name == "lazygit" and 1 or executable(name)
  end)
  t.stub(vim.fn, "jobstart", function(cmd, opts)
    runs[#runs + 1] = opts
    return 1
  end)
  return require("core.lazygit"), runs, root
end

local function floats()
  return vim.tbl_filter(function(win)
    return vim.api.nvim_win_get_config(win).relative ~= ""
  end, vim.api.nvim_list_wins())
end

local function lazygit_groups()
  return vim.tbl_filter(function(autocmd)
    return autocmd.group_name and autocmd.group_name:find("^myconfig%.lazygit%.") ~= nil
  end, vim.api.nvim_get_autocmds({ event = "VimResized" }))
end

return {
  {
    "a non-zero lazygit exit closes the float, drops the pending edit and warns",
    function(t)
      local lg, runs, root = lazygit_run(t)
      local previous = vim.api.nvim_get_current_win()
      local before = vim.api.nvim_buf_get_name(0)
      local groups = #lazygit_groups()
      lg.open()
      t.eq(#lazygit_groups(), groups + 1, "VimResized group added")
      t.eq(#floats(), 1, "float open")
      lg.edit(vim.fs.joinpath(root, "src/a.ts"), 2)
      runs[1].on_exit(1, 2)
      t.eq(#floats(), 0, "float closed")
      t.eq(#lazygit_groups(), groups, "VimResized group removed")
      t.eq(vim.api.nvim_get_current_win(), previous, "focus back")
      t.eq(vim.api.nvim_buf_get_name(0), before, "the edit was not opened")
      t.ok(t.noted("exited with code 2"), vim.inspect(t.notes()))
      lg.open()
      runs[2].on_exit(2, 0)
      t.eq(vim.api.nvim_buf_get_name(0), before, "a later clean exit opens nothing stale")
    end,
  },
  {
    "a clean lazygit exit still closes the float and opens the pending edit at its line",
    function(t)
      local lg, runs, root = lazygit_run(t)
      lg.open()
      local target = vim.fs.joinpath(root, "src/a.ts")
      lg.edit(target, 2)
      runs[1].on_exit(1, 0)
      t.eq(#floats(), 0)
      t.eq(vim.api.nvim_buf_get_name(0), target)
      t.eq(vim.api.nvim_win_get_cursor(0)[1], 2)
    end,
  },
}
