local spelling = require("settings.lsp.spelling")
local plain_text = require("core.text").word
local trust = require("core.trust")
local user = require("user.settings")

local M = {}

local roots = {}
local started = {}
local refusals = {}

local KEPT_COPIES = 5
local ROOT_MARKERS = { ".codebook", "codebook.toml", ".codebook.toml", ".git" }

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

local function same_file(a, b)
  if not a or not b then
    return a == b
  end
  return a.ino == b.ino and a.dev == b.dev
end

local function has_acl(path)
  local ok, ffi = pcall(require, "ffi")
  if not ok then
    return true
  end
  pcall(ffi.cdef, "long lgetxattr(const char *path, const char *name, void *value, size_t size);")
  local found, size, err = pcall(function()
    local size = tonumber(ffi.C.lgetxattr(path, "system.posix_acl_access", nil, 0))
    return size, ffi.errno()
  end)
  return not found or size ~= -1 or (err ~= 61 and err ~= 95)
end

local function open_folder(path)
  local uid = vim.uv.getuid()
  local private_group = vim.uv.getgid() == uid
  local child, dir = path, vim.fs.dirname(path)
  while true do
    local stat = vim.uv.fs_lstat(dir)
    if not stat or stat.type ~= "directory" then
      return child, false
    end
    local mode = stat.mode
    local sticky = bit.band(mode, 512) ~= 0
    local by_others = bit.band(mode, 2) ~= 0
    local by_group = bit.band(mode, 16) ~= 0
      and (stat.gid ~= vim.uv.getgid() or not private_group or has_acl(dir))
    if (stat.uid ~= uid and stat.uid ~= 0) or ((by_others or by_group) and not sticky) then
      return child, true
    end
    local parent = vim.fs.dirname(dir)
    if parent == dir then
      return nil
    end
    child, dir = dir, parent
  end
end

local function renamable(path)
  local open, by_others = open_folder(path)
  while open and not by_others and vim.fs.dirname(open) ~= open do
    open, by_others = open_folder(vim.fs.dirname(open))
  end
  return by_others and ("%s can be renamed by another user"):format(open) or nil
end

local function pin_root(root)
  local path = vim.fs.normalize(root, { expand_env = false })
  local cwd = vim.uv.cwd()
  local before = vim.uv.fs_stat(".")
  if not cwd or not before then
    return nil
  end
  if not vim.uv.chdir(root) then
    return false, renamable(path) or "no folder there"
  end
  local pin = { path = vim.uv.cwd(), stat = vim.uv.fs_stat(".") }
  if not vim.uv.chdir(cwd) or not same_file(vim.uv.fs_stat("."), before) then
    vim.notify(
      ("codebook: the working directory %s changed while the project root was checked"):format(
        vim.fn.strtrans(cwd)
      ),
      vim.log.levels.ERROR
    )
  end
  if pin.path ~= path or not pin.stat then
    return false, renamable(path) or "a link in its path"
  end
  local open = open_folder(pin.path)
  if open then
    return false, renamable(pin.path) or ("%s changed while it was checked"):format(open)
  end
  return pin
end

local function root_pin(client)
  if roots[client.id] == nil and client.root_dir then
    local pin, reason = pin_root(client.root_dir)
    if pin and not same_file(pin.stat, started[client.id]) then
      pin, reason = false, "not the folder found when codebook started"
    end
    roots[client.id], refusals[client.id] = pin, reason
  end
  return roots[client.id] or nil
end

local function writable_dictionary(client)
  local path = project_dictionary(client.root_dir)
  local inside = path and client.root_dir and vim.fs.relpath(client.root_dir, path)
  if not inside then
    return path ~= nil
  end
  local pinned = root_pin(client)
  if not pinned then
    local reason = roots[client.id] == nil
        and ("Neovim's working directory no longer exists, so %s could not be checked"):format(
          client.root_dir
        )
      or ("%s could not be pinned: %s"):format(
        client.root_dir,
        refusals[client.id] or "codebook stopped"
      )
    vim.notify("codebook: words not added, " .. vim.fn.strtrans(reason), vim.log.levels.WARN)
    return false
  end
  if not same_file(vim.uv.fs_stat(client.root_dir), pinned.stat) then
    vim.notify(
      ("codebook: words not added, %s is no longer the folder that was checked"):format(
        vim.fn.strtrans(client.root_dir)
      ),
      vim.log.levels.WARN
    )
    return false
  end
  local dir = client.root_dir
  for part in vim.gsplit(inside, "/", { plain = true }) do
    dir = vim.fs.joinpath(dir, part)
    local stat = vim.uv.fs_lstat(dir)
    if stat and stat.type == "link" then
      vim.notify(
        ("codebook: words not added, %s is a symbolic link"):format(vim.fn.strtrans(dir)),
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
  root_markers = {},
  root_dir = function(bufnr, on_dir)
    local name = vim.api.nvim_buf_get_name(bufnr)
    if vim.bo[bufnr].buftype == "" and name ~= "" and not name:find("^/") then
      return
    end
    local start = name:find("^/") and vim.bo[bufnr].buftype == "" and name or vim.uv.cwd()
    on_dir(start and trust.find_root(start, ROOT_MARKERS) or nil)
  end,
  exit_timeout = 500,
  init_options = {
    logLevel = "info",
    checkWhileTyping = true,
    diagnosticSeverity = "hint",
  },
  handlers = {
    ["textDocument/publishDiagnostics"] = spelling.handler,
  },
  on_exit = function(_, _, client_id)
    roots[client_id] = false
    started[client_id] = nil
    refusals[client_id] = nil
  end,
  commands = {
    ["codebook.addWord"] = add_lowercase,
    ["codebook.addWordGlobal"] = add_lowercase,
  },
  on_init = function(client)
    if client.root_dir then
      roots[client.id], refusals[client.id] = pin_root(client.root_dir)
      if roots[client.id] == nil then
        local root = vim.fs.normalize(client.root_dir, { expand_env = false })
        local before = vim.uv.fs_realpath(client.root_dir)
        local stat = vim.uv.fs_lstat(client.root_dir)
        local after = vim.uv.fs_realpath(client.root_dir)
        started[client.id] = before == root
            and after == root
            and stat
            and stat.type == "directory"
            and stat
          or nil
      end
    end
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

local function in_folder(root, pinned, parts, create, action, missing)
  local cwd = vim.uv.cwd()
  local before = vim.uv.fs_stat(".")
  if not cwd or not before or not vim.uv.chdir(root) then
    return nil
  end
  local ok, result = xpcall(function()
    if pinned and not same_file(vim.uv.fs_stat("."), pinned) then
      return nil
    end
    for _, part in ipairs(parts) do
      local stat = vim.uv.fs_lstat(part)
      if not stat and not create then
        return missing
      end
      if not stat then
        vim.uv.fs_mkdir(part, 493)
        stat = vim.uv.fs_lstat(part)
      end
      if
        not stat
        or stat.type ~= "directory"
        or not vim.uv.chdir(part)
        or not same_file(vim.uv.fs_stat("."), stat)
      then
        return nil
      end
    end
    return action()
  end, debug.traceback)
  if not vim.uv.chdir(cwd) or not same_file(vim.uv.fs_stat("."), before) then
    vim.notify(
      ("codebook: the working directory %s changed while the dictionary was written, now %s"):format(
        vim.fn.strtrans(cwd),
        vim.fn.strtrans(vim.uv.cwd() or "?")
      ),
      vim.log.levels.ERROR
    )
  end
  if not ok then
    error(result)
  end
  return result
end

local function dictionary_location(client, path)
  local rel = client.root_dir and vim.fs.relpath(client.root_dir, path)
  if rel then
    local pinned = root_pin(client)
    if not pinned then
      return nil
    end
    local parts = vim.split(rel, "/", { plain = true })
    local name = table.remove(parts)
    return pinned.path, pinned.stat, parts, name
  end
  local dir = vim.fs.dirname(path)
  pcall(vim.fn.mkdir, dir, "p")
  return dir, nil, {}, vim.fs.basename(path)
end

local function read_dictionary(client, path)
  local root, pinned, parts, name = dictionary_location(client, path)
  local found = root
    and in_folder(root, pinned, parts, false, function()
      local stat = vim.uv.fs_lstat(name)
      if not stat then
        return { true }
      end
      local text = stat.type == "file" and trust.read_file(name, user.treesitter.max_filesize, stat)
      return { text ~= false and text ~= nil, text or nil, stat }
    end, { true })
  if not found then
    return false
  end
  return found[1], found[2], found[3]
end

local function write_dictionary(client, path, text, expect)
  local root, pinned, parts, name = dictionary_location(client, path)
  if not root then
    return nil
  end
  return in_folder(root, pinned, parts, not expect, function()
    if not same_file(vim.uv.fs_lstat(name), expect) then
      return nil
    end
    local tmp = ("%s.%d.%d.tmp"):format(name, vim.uv.os_getpid(), vim.uv.hrtime())
    local fd = vim.uv.fs_open(tmp, "wx", expect and bit.band(expect.mode, 511) or 438)
    if not fd then
      return nil
    end
    local written = vim.uv.fs_write(fd, text, 0) == #text
    local stat = written and vim.uv.fs_fstat(fd) or nil
    vim.uv.fs_close(fd)
    if
      not stat
      or not same_file(vim.uv.fs_lstat(name), expect)
      or not vim.uv.fs_rename(tmp, name)
    then
      vim.uv.fs_unlink(tmp)
      return nil
    end
    return stat
  end)
end

local function save_copy(text)
  local dir = vim.fs.joinpath(vim.fn.stdpath("state"), "myconfig")
  vim.fn.mkdir(dir, "p", 448)
  local name = ("codebook-words-%d.toml"):format(vim.uv.hrtime())
  local copy = vim.fs.joinpath(dir, name)
  local fd = vim.uv.fs_open(copy, "wx", 384)
  if not fd then
    return nil
  end
  local written = vim.uv.fs_write(fd, text, 0) == #text
  vim.uv.fs_close(fd)
  if not written then
    vim.uv.fs_unlink(copy)
    return nil
  end
  local own = vim.uv.fs_stat(copy)
  if not own then
    return copy
  end
  local function before(a, b)
    if a.sec ~= b.sec then
      return a.sec < b.sec
    end
    if a.nsec ~= b.nsec or not a.stamp or not b.stamp then
      return a.nsec < b.nsec
    end
    return a.stamp < b.stamp
  end
  local copies = {}
  for entry, kind in vim.fs.dir(dir) do
    local stat = kind == "file"
      and entry ~= name
      and entry:match("^codebook%-words%-%d+%.toml$")
      and vim.uv.fs_lstat(vim.fs.joinpath(dir, entry))
    if stat and stat.type == "file" then
      if not before(own.mtime, stat.mtime) then
        copies[#copies + 1] = {
          sec = stat.mtime.sec,
          nsec = stat.mtime.nsec,
          name = entry,
          stamp = tonumber(entry:match("%d+")),
        }
      end
    end
  end
  table.sort(copies, before)
  for i = 1, #copies - KEPT_COPIES + 1 do
    vim.uv.fs_unlink(vim.fs.joinpath(dir, copies[i].name))
  end
  return copy
end

local function remove_dictionary(client, path, expect)
  local root, pinned, parts, name = dictionary_location(client, path)
  return root
    and in_folder(root, pinned, parts, false, function()
      return same_file(vim.uv.fs_lstat(name), expect) and vim.uv.fs_unlink(name) or nil
    end)
end

local function words_array(text)
  local head = text:match("^()words%s*=%s*%[") or text:match("\n()words%s*=%s*%[")
  local lines = "\n" .. text
  local keys = select(2, lines:gsub("\n[ \t]*[\"']?words[\"']?[ \t]*=", ""))
  if
    keys > (head and 1 or 0)
    or text:sub(1, 3) == "\239\187\191"
    or text:find('"""', 1, true)
    or text:find("'''", 1, true)
    or lines:find("\n[ \t]*[\"']?words[\"']?[ \t]*%.")
    or lines:find("\n[ \t]*%[+[ \t]*[\"']?words")
    or lines:find('\n[ \t]*"[^"\n]*\\')
  then
    return false
  end
  if not head then
    return nil
  end
  if ("\n" .. text:sub(1, head - 1)):find("\n[ \t]*%[") then
    return false
  end
  local open = text:find("[", head, true)
  local _, close = text:find("%b[]", open)
  local body = close and text:sub(open + 1, close - 1):gsub('"[^"\\\n]*"', "")
  if not body or body:find("[^%s,]") then
    return false
  end
  return head, close
end

local function utf8_valid(word)
  local i = 1
  while i <= #word do
    local c, n, lo, hi = word:byte(i), 0, 0x80, 0xBF
    if c >= 0xC2 and c <= 0xDF then
      n = 1
    elseif c == 0xE0 then
      n, lo = 2, 0xA0
    elseif c == 0xED then
      n, hi = 2, 0x9F
    elseif c >= 0xE1 and c <= 0xEF then
      n = 2
    elseif c == 0xF0 then
      n, lo = 3, 0x90
    elseif c == 0xF4 then
      n, hi = 3, 0x8F
    elseif c >= 0xF1 and c <= 0xF3 then
      n = 3
    elseif c >= 0x80 then
      return false
    end
    for j = 1, n do
      local b = word:byte(i + j)
      if not b or b < (j == 1 and lo or 0x80) or b > (j == 1 and hi or 0xBF) then
        return false
      end
    end
    i = i + n + 1
  end
  return true
end

local function plain_word(word)
  return word ~= "" and not word:find('[%c%s"\\#%[%]]') and utf8_valid(word) and plain_text(word)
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
      local word = item.user_data and item.user_data.word or ""
      word = plain_word(word) and vim.fn.tolower(word) or ""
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
  if not (client.root_dir and vim.fs.relpath(client.root_dir, path)) then
    path = vim.uv.fs_realpath(path) or path
  end
  local readable, original, original_stat = read_dictionary(client, path)
  if not readable or words_array(original or "") == false then
    vim.notify(
      ("codebook: %s is not a dictionary this key can rewrite"):format(vim.fn.strtrans(path)),
      vim.log.levels.WARN
    )
    return
  end
  local before = dictionary_words(original)
  local copy = original and save_copy(original)
  if original and not copy then
    vim.notify("codebook: cannot keep a copy of the dictionary, left alone", vim.log.levels.WARN)
    return
  end
  local function finished()
    if copy then
      vim.uv.fs_unlink(copy)
    end
  end
  local ok, current = pcall(write_dictionary, client, path, with_words(original, {}), original_stat)
  if not ok or not current then
    finished()
    vim.notify(
      ("codebook: %s changed or cannot be written, left alone"):format(vim.fn.strtrans(path)),
      vim.log.levels.WARN
    )
    return
  end
  local function changed()
    vim.notify(
      ("codebook: %s changed or cannot be written during the rewrite%s"):format(
        vim.fn.strtrans(path),
        copy and ", the old dictionary is in " .. vim.fn.strtrans(copy) or ""
      ),
      vim.log.levels.WARN
    )
  end
  local function restore()
    rewriting = nil
    if original then
      local ok, written = pcall(write_dictionary, client, path, original, current)
      if not ok or not written then
        changed()
        return
      end
    else
      pcall(remove_dictionary, client, path, current)
    end
    finished()
    vim.notify("codebook: project dictionary left as it was")
  end
  local function rewrite(results, _, timed_out)
    rewriting = nil
    if not results then
      restore()
      return
    end
    if timed_out and #timed_out > 0 then
      vim.notify(
        ("codebook: %d file(s) timed out in the scan (listed in :messages)"):format(#timed_out),
        vim.log.levels.WARN
      )
      restore()
      return
    end
    local words, seen = project_words(results)
    local ok, written = pcall(write_dictionary, client, path, with_words(original, words), current)
    if not ok or not written then
      changed()
      return
    end
    finished()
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
