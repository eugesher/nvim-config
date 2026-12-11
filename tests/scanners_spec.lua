local function live_timers()
  local set = {}
  vim.uv.walk(function(handle)
    if handle:get_type() == "timer" and not handle:is_closing() then
      set[handle] = true
    end
  end)
  return set
end

local function new_timers(before)
  local count = 0
  for handle in pairs(live_timers()) do
    if not before[handle] then
      count = count + 1
    end
  end
  return count
end

local function churn(t, buf, events, attach, settle)
  vim.api.nvim_set_current_buf(buf)
  local before = live_timers()
  attach(buf)
  for _ = 1, 1000 do
    for _, event in ipairs(events) do
      vim.api.nvim_exec_autocmds(event, { buf = buf })
    end
  end
  t.eq(new_timers(before), 1)
  if settle then
    settle()
  end
  vim.api.nvim_buf_delete(buf, { force = true })
  vim.wait(1000, function()
    return new_timers(before) == 0
  end, 10)
  t.eq(new_timers(before), 0)
end

local function fake_codebook(t, root, answer)
  local client
  client = {
    id = 4242,
    name = "codebook",
    root_dir = root,
    config = { filetypes = { "lua" } },
    attached_buffers = {},
    offset_encoding = "utf-16",
    get_language_id = function()
      return "lua"
    end,
    notify = function(_, method, params)
      if method == "textDocument/didOpen" then
        local diagnostics = answer(params.textDocument.uri)
        if diagnostics then
          vim.schedule(function()
            require("settings.lsp.spelling").handler(
              nil,
              { uri = params.textDocument.uri, diagnostics = diagnostics },
              { client_id = client.id }
            )
          end)
        end
      end
      return true
    end,
  }
  t.stub(vim.lsp, "get_clients", function(filter)
    return (filter or {}).name == "codebook" and { client } or {}
  end)
  t.stub(vim.lsp, "get_client_by_id", function(id)
    return id == client.id and client or nil
  end)
  return client
end

local function capture_echo(t)
  local echoes = {}
  t.stub(vim.api, "nvim_echo", function(chunks, history, opts)
    local text = {}
    for _, chunk in ipairs(chunks) do
      text[#text + 1] = chunk[1]
    end
    echoes[#echoes + 1] = {
      text = table.concat(text),
      history = history,
      status = type(opts) == "table" and opts.status or nil,
    }
    return 1
  end)
  return echoes
end

local function hit(word, line, character)
  return {
    range = {
      start = { line = line, character = character },
      ["end"] = { line = line, character = character + #word },
    },
    message = ("Possible spelling issue '%s'."):format(word),
  }
end

local function rewrite_with(t, timed_out)
  local spelling = require("settings.lsp.spelling")
  local codebook = require("settings.lsp.servers.codebook")
  local root = t.project("rewrite", { ["a.lua"] = "return 1\n" })
  local dictionary = t.path("dictionary", "words.toml")
  t.write(dictionary, 'words = ["alpha", "beta"]\n')
  t.stub(require("user.settings").spelling, "project_dictionary", dictionary)
  t.buffer(vim.fs.joinpath(root, "a.lua"))
  local client = { id = 4343, name = "codebook", root_dir = root }
  t.stub(vim.lsp, "get_clients", function(filter)
    return (filter or {}).name == "codebook" and { client } or {}
  end)
  local scanning, finished = false, false
  t.stub(spelling, "project_scanning", function()
    return scanning
  end)
  t.stub(spelling, "wait_for_dictionary", function(_, _, _, callback)
    vim.schedule(function()
      callback(true)
    end)
    return function() end
  end)
  t.stub(spelling, "clear_project", function() end)
  t.stub(spelling, "scan_project", function(opts)
    scanning = true
    vim.schedule(function()
      scanning = false
      opts.done({
        [vim.fs.joinpath(root, "a.lua")] = { { user_data = { word = "gamma" } } },
      }, client, timed_out)
      finished = true
    end)
  end)
  codebook.rewrite_dictionary()
  t.wait(function()
    return finished
  end)
  t.ok(finished, "the scan never finished")
  return t.read(dictionary)
end

return {
  {
    "unused markers: 1,000 cancelled refreshes leave one timer, closed on wipe",
    function(t)
      local unused = require("settings.lsp.unused")
      local buf = vim.api.nvim_create_buf(true, false)
      churn(t, buf, { "TextChanged", "InsertLeave", "WinScrolled", "BufEnter" }, function()
        unused.toggle()
      end)
    end,
  },
  {
    "spelling path check: 1,000 cancelled syncs leave one timer, closed on wipe",
    function(t)
      local spelling = require("settings.lsp.spelling")
      local root = t.project("spelling-timer", { ["routes.lua"] = 'return "/api/usres"\n' })
      local buf = t.buffer(vim.fs.joinpath(root, "routes.lua"))
      local opened = 0
      local client = {
        name = "codebook",
        notify = function(_, method)
          if method == "textDocument/didOpen" then
            opened = opened + 1
          end
          return true
        end,
      }
      t.stub(vim.lsp, "get_clients", function(filter)
        return (filter or {}).name == "codebook" and { client } or {}
      end)
      spelling.setup()
      local ok, err = pcall(churn, t, buf, { "TextChanged", "InsertLeave" }, function()
        vim.api.nvim_exec_autocmds("LspAttach", {
          group = "myconfig_spelling",
          buf = buf,
          data = { client_id = 0 },
        })
      end, function()
        vim.wait(800, function()
          return false
        end)
        t.eq(opened, 1)
      end)
      pcall(vim.api.nvim_del_augroup_by_name, "myconfig_spelling")
      pcall(vim.keymap.del, "n", "<leader>xs")
      pcall(vim.keymap.del, "n", "<leader>xS")
      if not ok then
        error(err, 0)
      end
    end,
  },
  {
    "project scan without rg ends with an error instead of running forever",
    function(t)
      local spelling = require("settings.lsp.spelling")
      local root = t.project("no-rg", { ["a.lua"] = "return 1\n" })
      t.buffer(vim.fs.joinpath(root, "a.lua"))
      fake_codebook(t, root, function()
        return {}
      end)
      local echoes = capture_echo(t)
      local empty = t.path("empty-bin")
      vim.fn.mkdir(empty, "p")
      t.setenv("PATH", empty)
      local result, called = false, false
      spelling.scan_project({
        done = function(found)
          result, called = found, true
        end,
      })
      t.wait(function()
        return called
      end)
      t.ok(called, "done was not called")
      t.eq(result, nil)
      t.eq(spelling.project_scanning(), false)
      local last = echoes[#echoes]
      t.eq(last.status, "failed")
      t.ok(last.text:match("^rg: ENOENT") ~= nil, last.text)
    end,
  },
  {
    "a spelling file that times out keeps its hits and is counted in the summary",
    function(t)
      local spelling = require("settings.lsp.spelling")
      t.stub(require("user.settings").spelling, "scan_timeout", 100)
      local root = t.project("partial", {
        ["a.lua"] = 'local x = "recieve /api/usres"\n',
        ["b.lua"] = "local teh = 1\n",
      })
      t.buffer(vim.fs.joinpath(root, "b.lua"))
      local a = vim.uri_from_fname(vim.fs.joinpath(root, "a.lua"))
      local b = vim.uri_from_fname(vim.fs.joinpath(root, "b.lua"))
      fake_codebook(t, root, function(uri)
        if uri == a then
          return { hit("recieve", 0, 11) }
        elseif uri == b then
          return { hit("teh", 0, 6) }
        end
      end)
      local echoes = capture_echo(t)
      local results, called = nil, false
      spelling.scan_project({
        done = function(found)
          results, called = found, true
        end,
      })
      t.wait(function()
        return called
      end, 5000)
      t.ok(called, "done was not called")
      local words = {}
      for path, items in pairs(results) do
        for _, item in ipairs(items) do
          words[#words + 1] = vim.fs.basename(path) .. ":" .. item.user_data.word
        end
      end
      table.sort(words)
      t.eq(words, { "a.lua:recieve", "b.lua:teh" })
      local summary = echoes[#echoes]
      t.eq(summary.status, "success")
      t.eq(summary.text, "2 spelling issues in 2 files, 1 files timed out")
      local listed = vim.tbl_filter(function(echo)
        return echo.history == true and echo.status == nil
      end, echoes)
      t.eq(#listed, 1)
      t.eq(listed[1].text, "Spelling issues: timed out, partial results: a.lua")
    end,
  },
  {
    "a spelling scan with no timeout keeps the old summary and lists nothing",
    function(t)
      local spelling = require("settings.lsp.spelling")
      local root = t.project("complete", { ["b.lua"] = "local teh = 1\n" })
      t.buffer(vim.fs.joinpath(root, "b.lua"))
      fake_codebook(t, root, function()
        return { hit("teh", 0, 6) }
      end)
      local echoes = capture_echo(t)
      local called = false
      spelling.scan_project({
        done = function()
          called = true
        end,
      })
      t.wait(function()
        return called
      end, 5000)
      t.ok(called, "done was not called")
      t.eq(echoes[#echoes].text, "1 spelling issues in 1 files")
      t.eq(#vim.tbl_filter(function(echo)
        return echo.status == nil
      end, echoes), 0)
    end,
  },
  {
    "<leader>cW leaves the dictionary alone when a file timed out",
    function(t)
      local text = rewrite_with(t, { "/project/slow.lua" })
      t.eq(text, 'words = ["alpha", "beta"]\n')
      t.ok(t.noted("1 file%(s%) timed out"), vim.inspect(t.notes()))
      t.ok(t.noted("left as it was"), vim.inspect(t.notes()))
    end,
  },
  {
    "<leader>cW still rewrites the dictionary after a full scan",
    function(t)
      local text = rewrite_with(t, {})
      t.ok(text:find('"gamma"', 1, true) ~= nil and not text:find("alpha", 1, true), text)
      t.ok(t.noted("rewritten, 1 word"), vim.inspect(t.notes()))
    end,
  },
  {
    "spelling scan lists hits by line, then by column, whatever order they arrive in",
    function(t)
      local spelling = require("settings.lsp.spelling")
      local root = t.project("order", { ["a.lua"] = "-- one teh two wrold\n-- recieve adress\n" })
      t.buffer(vim.fs.joinpath(root, "a.lua"))
      local a = vim.uri_from_fname(vim.fs.joinpath(root, "a.lua"))
      fake_codebook(t, root, function(uri)
        if uri == a then
          return {
            hit("adress", 1, 11),
            hit("wrold", 0, 15),
            hit("recieve", 1, 3),
            hit("teh", 0, 7),
          }
        end
        return {}
      end)
      capture_echo(t)
      local results, called = nil, false
      spelling.scan_project({
        done = function(found)
          results, called = found, true
        end,
      })
      t.wait(function()
        return called
      end, 5000)
      t.ok(called, "done was not called")
      local order = vim.tbl_map(function(item)
        return ("%d:%d %s"):format(item.lnum, item.col, item.user_data.word)
      end, results[vim.fs.joinpath(root, "a.lua")] or {})
      t.eq(order, { "1:8 teh", "1:16 wrold", "2:4 recieve", "2:12 adress" })
    end,
  },
}
