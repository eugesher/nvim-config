local OLD_INDENT = {
  "",
  "checkhealth",
  "help",
  "man",
  "gitcommit",
  "lazy",
  "mason",
  "neo-tree",
  "trouble",
  "aerial",
  "dbui",
  "dap-view",
  "dap-view-term",
  "dap-repl",
  "lazygit",
}

local function set(list)
  local out = {}
  for _, item in ipairs(list) do
    out[item] = (out[item] or 0) + 1
  end
  return out
end

local OLD = {
  autosession = {
    "neo-tree",
    "oil",
    "dbui",
    "dbout",
    "dap-view",
    "dap-view-term",
    "dap-repl",
    "neotest-summary",
    "neotest-output-panel",
    "coverage",
    "trouble",
    "aerial",
    "lazygit",
    "lazy",
    "mason",
    "checkhealth",
    "help",
    "qf",
  },
  dropbar = {
    "neo-tree",
    "trouble",
    "dbui",
    "dbout",
    "dap-view",
    "dap-view-term",
    "dap-repl",
    "aerial",
    "aerial-nav",
    "oil",
    "lazygit",
    "help",
    "qf",
    "lazy",
    "mason",
    "checkhealth",
  },
  whichkey = { "neo-tree", "dbui", "dap-view", "trouble", "aerial", "lazygit" },
  lualine = {
    "neo-tree",
    "trouble",
    "dbui",
    "dap-view",
    "dap-view-term",
    "dap-repl",
    "aerial",
    "lazygit",
  },
  statuscol = {
    "neo-tree",
    "trouble",
    "dbui",
    "dap-view",
    "dap-view-term",
    "dap-repl",
    "aerial",
    "oil",
    "lazygit",
  },
  context = {
    "neo-tree",
    "trouble",
    "aerial",
    "dbui",
    "dap-view",
    "dap-repl",
    "lazygit",
    "lazy",
    "mason",
    "help",
    "qf",
    "checkhealth",
  },
}

local function panels_except(t, list, old, except)
  local panels = require("user.settings").ui.panels
  local got = set(list)
  for name, count in pairs(got) do
    t.eq(count, 1, name)
  end
  for _, name in ipairs(except) do
    t.eq(got[name], nil, name)
  end
  for _, name in ipairs(panels) do
    if not vim.tbl_contains(except, name) then
      t.eq(got[name], 1, name)
    end
  end
  for _, name in ipairs(old) do
    t.eq(got[name], 1, name)
  end
  t.eq(vim.tbl_count(got), #panels - #except)
end

local buffers = 0

local function filetype_buffer(filetype)
  buffers = buffers + 1
  local buf = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_buf_set_name(buf, vim.fs.joinpath(vim.fn.getcwd(), "panel-" .. buffers .. ".txt"))
  vim.bo[buf].filetype = filetype
  return buf
end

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

return {
  {
    "user.ui.panels names each panel filetype once",
    function(t)
      local panels = require("user.settings").ui.panels
      t.ok(#panels > 0, "empty list")
      for name, count in pairs(set(panels)) do
        t.ok(type(name) == "string" and name ~= "", vim.inspect(name))
        t.eq(count, 1, name)
      end
    end,
  },
  {
    "indent excludes every panel, its own extras and every filetype it excluded before but lspinfo",
    function(t)
      local panels = require("user.settings").ui.panels
      local excluded = set(require("settings.ui.indent").opts.exclude.filetypes)
      for _, name in ipairs(panels) do
        t.eq(excluded[name], 1, name)
      end
      for _, name in ipairs(OLD_INDENT) do
        t.eq(excluded[name], 1, name)
      end
      t.eq(excluded.lspinfo, nil, "dead lspinfo filetype")
      t.eq(vim.tbl_count(excluded), #panels + 3)
    end,
  },
  {
    "auto-session skips and closes every panel, as before and from user.ui.panels",
    function(t)
      local opts = require("settings.session.autosession").opts
      panels_except(t, opts.bypass_save_filetypes, OLD.autosession, {})
      panels_except(t, opts.close_filetypes_on_save, OLD.autosession, {})
    end,
  },
  {
    "which-key is off in every panel except the ones in panel_exceptions.whichkey",
    function(t)
      local user = require("user.settings")
      local disable = require("settings.whichkey.whichkey").opts.disable
      panels_except(t, disable.ft, OLD.whichkey, user.ui.panel_exceptions.whichkey)
      t.eq(disable.bt, { "terminal" })
    end,
  },
  {
    "lualine ignores focus on every panel except the ones in panel_exceptions.lualine",
    function(t)
      local user = require("user.settings")
      t.stub(package.loaded, "settings.ui.theme", {
        lualine_theme = function()
          return "auto"
        end,
      })
      local ignore = require("settings.ui.lualine").opts().options.ignore_focus
      panels_except(t, ignore, OLD.lualine, user.ui.panel_exceptions.lualine)
    end,
  },
  {
    "statuscol ignores every panel and no empty filetype",
    function(t)
      local builtin = setmetatable({}, {
        __index = function()
          return function() end
        end,
      })
      t.stub(package.loaded, "statuscol.builtin", builtin)
      local opts = require("settings.ui.statuscol").opts()
      panels_except(t, opts.ft_ignore, OLD.statuscol, {})
      t.eq(opts.bt_ignore, { "nofile", "terminal", "help", "prompt", "quickfix" })
    end,
  },
  {
    "treesitter-context does not attach to a panel and still attaches to code",
    function(t)
      local on_attach = require("settings.treesitter.treesitter-context").opts.on_attach
      local function attaches(filetype)
        local buf = filetype_buffer(filetype)
        local result = on_attach(buf)
        vim.api.nvim_buf_delete(buf, { force = true })
        return result
      end
      for _, name in ipairs(require("user.settings").ui.panels) do
        t.eq(attaches(name), false, name)
      end
      for _, name in ipairs(OLD.context) do
        t.eq(attaches(name), false, name)
      end
      t.eq(attaches("lua"), true)
    end,
  },
  {
    "dropbar shows no breadcrumbs in a panel and still shows them in a file",
    function(t)
      t.stub(package.loaded, "dropbar.configs", {
        opts = auto({
          bar = {
            enable = function()
              return true
            end,
          },
          symbol = { on_click = function() end },
        }),
      })
      local dropbar = require("settings.structure.dropbar")
      dropbar.opts()
      t.stub(_G, "dropbar", function()
        return "crumbs"
      end)
      local function shown(filetype)
        local buf = filetype_buffer(filetype)
        vim.api.nvim_set_current_buf(buf)
        local bar = dropbar.statusline()
        vim.api.nvim_buf_delete(buf, { force = true })
        return bar
      end
      for _, name in ipairs(require("user.settings").ui.panels) do
        t.eq(shown(name), "", name)
      end
      for _, name in ipairs(OLD.dropbar) do
        t.eq(shown(name), "", name)
      end
      t.eq(shown("lua"), "crumbs")
    end,
  },
}
