local PUBLISH = "textDocument/publishDiagnostics"
local PULL = "textDocument/diagnostic"
local REGISTER = "client/registerCapability"
local UNNECESSARY = vim.lsp.protocol.DiagnosticTag.Unnecessary
local HINT = vim.lsp.protocol.DiagnosticSeverity.Hint
local WARNING = vim.lsp.protocol.DiagnosticSeverity.Warning

local GROUPS = { "myconfig_annotations", "settings_lsp_attach", "settings_lualine" }

local function isolated(fn)
  return function(t)
    local saved = vim.deepcopy(vim.diagnostic.config())
    local ok, err = xpcall(fn, debug.traceback, t)
    local reset = vim.deepcopy(saved)
    for key in pairs(vim.diagnostic.config()) do
      if saved[key] == nil then
        reset[key] = false
      end
    end
    vim.diagnostic.config(reset)
    for _, group in ipairs(GROUPS) do
      pcall(vim.api.nvim_del_augroup_by_name, group)
    end
    if not ok then
      error(err, 0)
    end
  end
end

local function capture_handlers(t)
  local seen = {}
  for _, method in ipairs({ PUBLISH, PULL }) do
    t.stub(vim.lsp.handlers, method, function(_, result)
      seen[method] = result
      return "handled"
    end)
  end
  return seen
end

local function diagnostics(t)
  local seen = capture_handlers(t)
  require("core.diagnostics")
  return seen
end

local function fake_client(t, id, buf, methods)
  local client = {
    id = id,
    name = "deltas-fake",
    attached_buffers = { [buf] = true },
    supports_method = function(_, method)
      return vim.tbl_contains(methods, method)
    end,
  }
  local real = vim.lsp.get_client_by_id
  t.stub(vim.lsp, "get_client_by_id", function(client_id)
    if client_id == id then
      return client
    end
    return real(client_id)
  end)
  return client
end

local function buffer_maps(buf, lhs)
  return vim.tbl_filter(function(map)
    return map.lhs == lhs
  end, vim.api.nvim_buf_get_keymap(buf, "n"))
end

local function register(t)
  local buf = vim.api.nvim_create_buf(true, false)
  fake_client(t, 4242, buf, { "textDocument/rename", "textDocument/documentHighlight" })
  local calls = 0
  t.stub(vim.lsp.handlers, REGISTER, function()
    calls = calls + 1
    return vim.NIL
  end)
  require("settings.lsp.keymaps").setup()
  local params = { registrations = { { id = "r1", method = "textDocument/rename" } } }
  local function fire()
    return vim.lsp.handlers[REGISTER](nil, params, { client_id = 4242, method = REGISTER })
  end
  return buf, fire, function()
    return calls
  end
end

local function highlight_autocmds(buf)
  local events = vim.tbl_map(function(autocmd)
    return autocmd.event
  end, vim.api.nvim_get_autocmds({ group = "settings_lsp_highlight_" .. buf }))
  table.sort(events)
  return events
end

local HIGHLIGHT_EVENTS = { "CursorHold", "CursorHoldI", "CursorMoved", "CursorMovedI" }

local function move_to_file(t, response)
  local requests = {}
  local client = {
    id = 7,
    request = function(_, method, params, handler)
      requests[#requests + 1] = { method = method, params = params }
      if handler then
        handler(nil, response)
      end
    end,
  }
  local real = vim.lsp.get_client_by_id
  t.stub(vim.lsp, "get_client_by_id", function(id)
    if id == 7 then
      return client
    end
    return real(id)
  end)
  local choices
  t.stub(vim.ui, "select", function(items)
    choices = items
  end)
  local vtsls = require("settings.lsp.servers.vtsls")
  local range = { start = { line = 0, character = 0 }, ["end"] = { line = 0, character = 1 } }
  local ok, err = pcall(vtsls.config.commands["_typescript.moveToFileRefactoring"], {
    command = "_typescript.moveToFileRefactoring",
    arguments = { "action", vim.uri_from_fname(t.path("a.ts")), range },
  }, { client_id = 7, bufnr = 0 })
  return ok, choices, err
end

local function progress(t, value)
  t.stub(package.loaded, "lualine", { setup = function() end, refresh = function() end })
  require("settings.ui.lualine").config(nil, {})
  _G.deltas_progress = {
    pattern = value.kind,
    data = { client_id = 1, params = { token = "t", value = value } },
  }
  vim.v.errmsg = ""
  vim.cmd("silent! lua vim.api.nvim_exec_autocmds('LspProgress', _G.deltas_progress)")
  _G.deltas_progress = nil
  return vim.v.errmsg
end

return {
  {
    "DELTA-004 core/diagnostics.lua raises an unnecessary hint to a warning on publishDiagnostics",
    isolated(function(t)
      local seen = diagnostics(t)
      local result = {
        uri = "file:///deltas/a.ts",
        diagnostics = {
          { severity = HINT, tags = { UNNECESSARY }, message = "unused" },
          { severity = HINT, message = "plain hint" },
        },
      }
      t.eq(vim.lsp.handlers[PUBLISH](nil, result, { client_id = 1 }, {}), "handled")
      t.eq(seen[PUBLISH].diagnostics[1].severity, WARNING, "tagged hint")
      t.eq(seen[PUBLISH].diagnostics[2].severity, HINT, "untagged hint")
    end),
  },
  {
    "DELTA-004 core/diagnostics.lua raises tagged items and related documents on a pull response",
    isolated(function(t)
      local seen = diagnostics(t)
      local result = {
        kind = "full",
        items = { { severity = HINT, tags = { UNNECESSARY }, message = "unused" } },
        relatedDocuments = {
          ["file:///deltas/b.ts"] = {
            kind = "full",
            items = { { severity = HINT, tags = { UNNECESSARY }, message = "unused" } },
          },
        },
      }
      t.eq(vim.lsp.handlers[PULL](nil, result, { client_id = 1 }, {}), "handled")
      t.eq(seen[PULL].items[1].severity, WARNING, "items")
      t.eq(
        seen[PULL].relatedDocuments["file:///deltas/b.ts"].items[1].severity,
        WARNING,
        "relatedDocuments"
      )
    end),
  },
  {
    "DELTA-004 core/diagnostics.lua passes an empty result through untouched",
    isolated(function(t)
      local seen = diagnostics(t)
      t.eq(vim.lsp.handlers[PUBLISH](nil, nil, { client_id = 1 }, {}), "handled")
      t.eq(seen[PUBLISH], nil)
    end),
  },
  {
    "DELTA-004 spelling.lua sends a report for an unknown client through the global handler",
    isolated(function(t)
      local seen = diagnostics(t)
      local spelling = require("settings.lsp.spelling")
      local result = {
        uri = "file:///deltas/c.md",
        diagnostics = { { severity = HINT, tags = { UNNECESSARY }, message = "unused" } },
      }
      t.eq(spelling.handler(nil, result, { client_id = 987654 }, {}), "handled")
      t.eq(seen[PUBLISH].diagnostics[1].severity, WARNING, "core/diagnostics.lua wrapper ran")
    end),
  },
  {
    "DELTA-005 settings/lsp/keymaps.lua re-runs on_attach after a dynamic registration",
    isolated(function(t)
      local buf, fire, calls = register(t)
      t.eq(fire(), vim.NIL, "the core handler's result is returned")
      t.eq(calls(), 1, "the core handler ran once")
      t.eq(#buffer_maps(buf, "grn"), 1, "grn is buffer-local")
      t.eq(highlight_autocmds(buf), HIGHLIGHT_EVENTS, "highlight autocmds")
    end),
  },
  {
    "DELTA-005 settings/lsp/keymaps.lua duplicates nothing on a second registration",
    isolated(function(t)
      local buf, fire, calls = register(t)
      fire()
      local first = highlight_autocmds(buf)
      fire()
      t.eq(calls(), 2)
      t.eq(#buffer_maps(buf, "grn"), 1, "grn")
      t.eq(first, HIGHLIGHT_EVENTS, "after the first registration")
      t.eq(highlight_autocmds(buf), HIGHLIGHT_EVENTS, "after the second registration")
    end),
  },
  {
    "DELTA-005 settings/lsp/keymaps.lua ignores a registration from an unknown client",
    isolated(function(t)
      local buf, _, calls = register(t)
      local params = { registrations = { { id = "r2", method = "textDocument/rename" } } }
      local result = vim.lsp.handlers[REGISTER](nil, params, { client_id = 1234567 })
      t.eq(result, vim.NIL)
      t.eq(calls(), 1)
      t.eq(#buffer_maps(buf, "grn"), 0)
    end),
  },
  {
    "DELTA-006 core/diagnostics.lua: tags = vim.NIL raises today",
    isolated(function(t)
      diagnostics(t)
      local result = {
        uri = "file:///deltas/a.ts",
        diagnostics = { { severity = HINT, tags = vim.NIL, message = "x" } },
      }
      local ok = pcall(vim.lsp.handlers[PUBLISH], nil, result, { client_id = 1 }, {})
      t.eq(ok, false)
    end),
  },
  {
    "DELTA-006 core/diagnostics.lua: relatedDocuments = vim.NIL raises today",
    isolated(function(t)
      diagnostics(t)
      local result = { kind = "full", items = {}, relatedDocuments = vim.NIL }
      local ok = pcall(vim.lsp.handlers[PULL], nil, result, { client_id = 1 }, {})
      t.eq(ok, false)
    end),
  },
  {
    "DELTA-006 spelling.lua: diagnostics = vim.NIL reaches the global handler unchanged",
    isolated(function(t)
      local seen = capture_handlers(t)
      local spelling = require("settings.lsp.spelling")
      local result = { uri = "file:///deltas/c.md", diagnostics = vim.NIL }
      t.eq(spelling.handler(nil, result, { client_id = 987654 }, {}), "handled")
      t.eq(seen[PUBLISH].diagnostics, vim.NIL)
    end),
  },
  {
    "DELTA-006 vtsls.lua: body = vim.NIL offers only a new file",
    isolated(function(t)
      local ok, choices, err = move_to_file(t, { body = vim.NIL })
      t.ok(ok, tostring(err))
      t.eq(choices, { "New file…" })
    end),
  },
  {
    "DELTA-006 vtsls.lua: the move-to-file response handler raises on body.files = vim.NIL today",
    isolated(function(t)
      local ok, choices = move_to_file(t, { body = { files = vim.NIL } })
      t.eq(ok, false)
      t.eq(choices, nil)
    end),
  },
  {
    "DELTA-006 vtsls.lua: a list of files is offered after a new file",
    isolated(function(t)
      local ok, choices, err = move_to_file(t, { body = { files = { "/deltas/b.ts" } } })
      t.ok(ok, tostring(err))
      t.eq(choices, { "New file…", "/deltas/b.ts" })
    end),
  },
  {
    "DELTA-006 lualine.lua: a progress report with a message is tracked",
    isolated(function(t)
      t.eq(progress(t, { kind = "begin", title = "Indexing", message = "1/2" }), "")
    end),
  },
  {
    "DELTA-006 lualine.lua: message = vim.NIL raises in the LspProgress autocmd today",
    isolated(function(t)
      local errmsg = progress(t, { kind = "begin", title = "Indexing", message = vim.NIL })
      t.ok(errmsg:find("attempt to concatenate field 'message'", 1, true), errmsg)
    end),
  },
}
