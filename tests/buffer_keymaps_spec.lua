local function maps_with(buf, desc)
  local found = {}
  for _, mode in ipairs({ "n", "x", "v" }) do
    for _, map in
      ipairs(buf and vim.api.nvim_buf_get_keymap(buf, mode) or vim.api.nvim_get_keymap(mode))
    do
      if map.desc == desc then
        found[#found + 1] = mode .. " " .. map.lhs
      end
    end
  end
  return found
end

local function buffer_local(t, desc, setup)
  local other = vim.api.nvim_create_buf(true, false)
  local buf = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_set_current_buf(buf)
  setup(buf)
  t.ok(#maps_with(buf, desc) > 0, "buffer map " .. desc)
  t.eq(maps_with(nil, desc), {}, "no global map " .. desc)
  t.eq(maps_with(other, desc), {}, "no map in another buffer " .. desc)
  return buf
end

local function ftplugin(name)
  return function()
    vim.cmd.source(vim.env.TEST_REPO .. "/nvim/after/ftplugin/" .. name .. ".lua")
  end
end

return {
  {
    "http ftplugin keys stay buffer-local with buf = 0",
    function(t)
      t.stub(package.loaded, "kulala", {})
      buffer_local(t, "Run request under cursor", ftplugin("http"))
    end,
  },
  {
    "sql ftplugin keys stay buffer-local with buf = 0",
    function(t)
      buffer_local(t, "Execute buffer", ftplugin("sql"))
    end,
  },
  {
    "dbui ftplugin keys stay buffer-local and nowait with buf = 0",
    function(t)
      local buf = buffer_local(t, "Close database tab", ftplugin("dbui"))
      for _, map in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
        if map.desc == "Close database tab" then
          t.eq(map.nowait, 1)
        end
      end
    end,
  },
  {
    "gitsigns hunk keys are mapped in the attached buffer only",
    function(t)
      t.stub(
        package.loaded,
        "gitsigns",
        setmetatable({}, {
          __index = function()
            return function() end
          end,
        })
      )
      local on_attach = require("settings.git.gitsigns").opts.on_attach
      buffer_local(t, "Next hunk", function(buf)
        on_attach(buf)
      end)
    end,
  },
  {
    "git-conflict keys come with a detected conflict and go with its resolution",
    function(t)
      require("settings.git.git-conflict").init()
      local buf = buffer_local(t, "Next conflict", function()
        vim.api.nvim_exec_autocmds("User", { pattern = "GitConflictDetected" })
      end)
      vim.api.nvim_exec_autocmds("User", { pattern = "GitConflictResolved" })
      t.eq(maps_with(buf, "Next conflict"), {})
    end,
  },
  {
    "aerial symbol jumps are mapped in the attached buffer only",
    function(t)
      t.stub(package.loaded, "aerial", { prev = function() end, next = function() end })
      local on_attach = require("settings.structure.aerial").opts.on_attach
      buffer_local(t, "Next symbol", function(buf)
        on_attach(buf)
      end)
    end,
  },
  {
    "core.autocmds: q closes a help buffer, mapped in that buffer only",
    function(t)
      require("core.autocmds")
      buffer_local(t, "Close window", function(buf)
        vim.bo[buf].filetype = "help"
      end)
    end,
  },
  {
    "core.autocmds: restoring the cursor waits for that buffer's FileType only",
    function(t)
      require("core.autocmds")
      local path = t.write(t.path("restore.txt"), "a\nb\nc\n")
      local buf = vim.fn.bufadd(path)
      local before = #vim.api.nvim_get_autocmds({ event = "FileType", buffer = buf })
      vim.api.nvim_exec_autocmds("BufReadPre", { buffer = buf })
      t.eq(#vim.api.nvim_get_autocmds({ event = "FileType", buffer = buf }), before + 1)
    end,
  },
}
