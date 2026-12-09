local spelling = require("settings.lsp.spelling")
local user = require("user.settings")

local M = {}

local function project_dictionary(root)
  local path = user.spelling.project_dictionary
  if type(path) ~= "string" or path == "" then
    return nil
  end
  if vim.startswith(path, "/") or vim.startswith(path, "~") then
    return vim.fs.normalize(path)
  end
  if not root then
    return nil
  end
  return vim.fs.joinpath(root, path)
end

local function writable_dictionary(client)
  local path = project_dictionary(client.root_dir)
  local inside = path and client.root_dir and vim.fs.relpath(client.root_dir, path)
  if not inside then
    return path ~= nil
  end
  local dir = client.root_dir
  for part in vim.gsplit(inside, "/", { plain = true }) do
    dir = vim.fs.joinpath(dir, part)
    local stat = vim.uv.fs_lstat(dir)
    if stat and stat.type == "link" then
      vim.notify(
        ("codebook: words not added, %s is a symbolic link"):format(dir),
        vim.log.levels.WARN
      )
      return false
    end
  end
  return true
end

local function add_lowercase(command, ctx)
  local client = assert(vim.lsp.get_client_by_id(ctx.client_id))
  local arguments = {}
  for _, argument in ipairs(command.arguments or {}) do
    arguments[#arguments + 1] = type(argument) == "string" and vim.fn.tolower(argument) or argument
  end
  client:request(
    "workspace/executeCommand",
    { command = command.command, arguments = arguments },
    nil,
    ctx.bufnr
  )
end

M.config = {
  cmd = { "codebook-lsp", "serve" },
  filetypes = {
    "typescript",
    "typescriptreact",
    "javascript",
    "javascriptreact",
    "lua",
    "markdown",
    "json",
    "jsonc",
    "yaml",
    "html",
    "css",
    "sql",
    "http",
    "gitcommit",
  },
  root_markers = { ".codebook", "codebook.toml", ".codebook.toml", ".git" },
  exit_timeout = 500,
  init_options = {
    logLevel = "info",
    checkWhileTyping = true,
    diagnosticSeverity = "hint",
  },
  handlers = {
    ["textDocument/publishDiagnostics"] = spelling.handler,
  },
  commands = {
    ["codebook.addWord"] = add_lowercase,
    ["codebook.addWordGlobal"] = add_lowercase,
  },
  on_init = function(client)
    local request = client.request
    ---@diagnostic disable-next-line: duplicate-set-field
    client.request = function(self, method, params, ...)
      local command = method == "workspace/executeCommand" and params and params.command or ""
      if
        vim.startswith(command, "codebook.")
        and command ~= "codebook.addWordGlobal"
        and not writable_dictionary(client)
      then
        return false
      end
      return request(self, method, params, ...)
    end
  end,
  before_init = function(params, config)
    local path = project_dictionary(config.root_dir)
    if path then
      params.initializationOptions =
        vim.tbl_deep_extend("force", params.initializationOptions or {}, { configPath = path })
    end
  end,
}

local enabled = true

function M.toggle()
  enabled = not enabled
  vim.lsp.enable("codebook", enabled)
  vim.notify("codebook: spelling " .. (enabled and "enabled" or "disabled"))
end

local function unknown_words(bufnr, client)
  local namespaces = { vim.lsp.diagnostic.get_namespace(client.id), spelling.namespace }
  local seen, words = {}, {}
  for _, namespace in ipairs(namespaces) do
    for _, diagnostic in ipairs(vim.diagnostic.get(bufnr, { namespace = namespace })) do
      local ok, lines = pcall(
        vim.api.nvim_buf_get_text,
        bufnr,
        diagnostic.lnum,
        diagnostic.col,
        diagnostic.end_lnum,
        diagnostic.end_col,
        {}
      )
      local word = ok and vim.fn.tolower(table.concat(lines)) or ""
      if word ~= "" and not seen[word] then
        seen[word] = true
        words[#words + 1] = word
      end
    end
  end
  table.sort(words)
  return words
end

local function read_file(path)
  local file = io.open(path, "r")
  if not file then
    return nil
  end
  local text = file:read("*a")
  file:close()
  return text
end

local function write_file(path, text)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local file = assert(io.open(path, "w"))
  file:write(text)
  file:close()
end

local function words_array(text)
  local head = text:match("^()words%s*=%s*%[") or text:match("\n()words%s*=%s*%[")
  if not head then
    return nil
  end
  local open = text:find("[", head, true)
  local _, close = text:find("%b[]", open)
  return head, close
end

local function dictionary_words(text)
  local head, close = words_array(text or "")
  local words = {}
  if head then
    for word in text:sub(head, close):gmatch('"(.-)"') do
      words[word] = true
    end
  end
  return words
end

local function with_words(text, words)
  text = text or ""
  local quoted = vim.tbl_map(function(word)
    return ('    "%s",'):format((word:gsub('[\\"]', "\\%0")))
  end, words)
  local entry = #words == 0 and "words = []" or "words = [\n" .. table.concat(quoted, "\n") .. "\n]"
  local head, close = words_array(text)
  if not head then
    return entry .. "\n" .. text
  end
  return text:sub(1, head - 1) .. entry .. text:sub(close + 1)
end

function M.add_buffer_words()
  local bufnr = vim.api.nvim_get_current_buf()
  local client = vim.lsp.get_clients({ bufnr = bufnr, name = "codebook" })[1]
  if not client then
    vim.notify("codebook: not attached to this buffer", vim.log.levels.WARN)
    return
  end
  local words = unknown_words(bufnr, client)
  if #words == 0 then
    vim.notify("codebook: no unknown words in this buffer")
    return
  end
  if not writable_dictionary(client) then
    return
  end
  client:exec_cmd({
    title = "Add unknown words to dictionary",
    command = "codebook.addWord",
    arguments = words,
  }, { bufnr = bufnr })
  vim.notify("codebook: added " .. #words .. " word(s) to the project dictionary")
end

local function project_words(results)
  local seen, words = {}, {}
  for _, items in pairs(results) do
    for _, item in ipairs(items) do
      local word = vim.fn.tolower(item.user_data and item.user_data.word or "")
      if word ~= "" and not seen[word] then
        seen[word] = true
        words[#words + 1] = word
      end
    end
  end
  table.sort(words)
  return words, seen
end

local rewriting

function M.rewrite_dictionary()
  if rewriting then
    rewriting()
    return
  end
  if spelling.project_scanning() then
    spelling.cancel_project()
    return
  end
  local client = vim.lsp.get_clients({ bufnr = 0, name = "codebook" })[1]
  if not client then
    vim.notify("codebook: not attached to this buffer", vim.log.levels.WARN)
    return
  end
  local path = project_dictionary(client.root_dir)
  if not path or not writable_dictionary(client) then
    return
  end
  local original = read_file(path)
  local before = dictionary_words(original)
  local function restore()
    rewriting = nil
    if original then
      write_file(path, original)
    else
      os.remove(path)
    end
    vim.notify("codebook: project dictionary left as it was")
  end
  local function rewrite(results)
    rewriting = nil
    if not results then
      restore()
      return
    end
    local words, seen = project_words(results)
    write_file(path, with_words(original, words))
    spelling.clear_project()
    spelling.wait_for_dictionary(client, words, false, function() end)
    local added, removed = 0, 0
    for word in pairs(seen) do
      added = added + (before[word] and 0 or 1)
    end
    for word in pairs(before) do
      removed = removed + (seen[word] and 0 or 1)
    end
    vim.notify(
      ("codebook: project dictionary rewritten, %d word(s): %d added, %d removed"):format(
        #words,
        added,
        removed
      )
    )
  end
  write_file(path, with_words(original, {}))
  if next(before) then
    vim.notify("codebook: waiting for the server to reload the project dictionary")
  end
  local stop_waiting
  rewriting = function()
    if stop_waiting then
      stop_waiting()
    else
      spelling.cancel_project()
    end
  end
  stop_waiting = spelling.wait_for_dictionary(client, vim.tbl_keys(before), true, function(reloaded)
    stop_waiting = nil
    if not reloaded then
      restore()
      return
    end
    spelling.scan_project({ fresh = true, done = rewrite })
    if not spelling.project_scanning() then
      restore()
    end
  end)
end

function M.keymaps(_, _, map)
  map("n", "<leader>cw", M.add_buffer_words, "Add unknown words to dictionary")
  map("n", "<leader>cW", M.rewrite_dictionary, "Rewrite dictionary from the project's words")
end

return M
