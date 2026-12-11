local user = require("user.settings")
local icons = require("settings.icons").packages

local M = {}

M.cmd =
  { "Mason", "MasonInstall", "MasonUninstall", "MasonUninstallAll", "MasonLog", "MasonUpdate" }

M.opts = {
  install_root_dir = vim.fn.stdpath("data") .. "/mason",
  PATH = "prepend",
  log_level = vim.log.levels.INFO,
  max_concurrent_installers = 4,
  registries = {
    "github:mason-org/mason-registry"
      .. (user.mason.registry and ("@" .. user.mason.registry) or ""),
  },
  system_registries = { "github:mason-org/mason-system-registry" },
  registry_cache = {
    refresh = true,
    duration = 24 * 60 * 60,
  },
  firewall = {
    enabled = false,
    auto_managed = true,
  },
  providers = {
    "mason.providers.registry-api",
    "mason.providers.client",
  },
  github = {
    download_url_template = "https://github.com/%s/releases/download/%s/%s",
  },
  pip = {
    upgrade_pip = false,
    install_args = {},
  },
  npm = {
    install_args = {},
  },
  ui = {
    check_outdated_packages_on_open = true,
    border = user.ui.border,
    backdrop = 100,
    width = 0.8,
    height = 0.9,
    icons = {
      package_installed = icons.installed,
      package_pending = icons.pending,
      package_uninstalled = icons.uninstalled,
    },
    keymaps = {
      toggle_package_expand = "<CR>",
      install_package = "i",
      update_package = "u",
      check_package_version = "c",
      update_all_packages = "U",
      check_outdated_packages = "C",
      uninstall_package = "X",
      cancel_installation = "<C-c>",
      apply_language_filter = "<C-f>",
      toggle_package_install_log = "<CR>",
      toggle_help = "g?",
    },
  },
}

local function pinned(name, versions)
  local version = versions[name]
  return version and (name .. "@" .. version) or name
end

local lspconfig_opts = {
  ensure_installed = vim.tbl_map(function(server)
    return pinned(server, user.mason.servers)
  end, require("settings.lsp.lspconfig").servers),
  automatic_enable = false,
}

M.extra_tools = { "prettierd", "prettier", "stylua", "js-debug-adapter", "sql-formatter" }

local function ensure_extra_tools()
  local registry = require("mason-registry")
  local missing = vim.tbl_filter(function(name)
    return not registry.is_installed(name)
  end, M.extra_tools)
  if #missing == 0 then
    return
  end
  registry.refresh(function()
    vim.notify("Mason: installing " .. table.concat(missing, ", "), vim.log.levels.INFO)
    for _, name in ipairs(missing) do
      local ok, pkg = pcall(registry.get_package, name)
      if ok then
        pcall(pkg.install, pkg, { version = user.mason.tools[name] })
      else
        vim.notify(("Mason: unknown package %q"):format(name), vim.log.levels.WARN)
      end
    end
  end)
end

local function enable_on_install()
  local servers = require("settings.lsp.lspconfig").servers
  require("mason-registry"):on(
    "package:install:success",
    vim.schedule_wrap(function(pkg)
      local name = require("mason-lspconfig").get_mappings().package_to_lspconfig[pkg.name]
      if name and vim.tbl_contains(servers, name) then
        vim.lsp.enable(name)
      end
    end)
  )
end

function M.config(_, opts)
  require("mason").setup(opts)
  require("mason-lspconfig").setup(lspconfig_opts)
  enable_on_install()
  ensure_extra_tools()
end

return M
