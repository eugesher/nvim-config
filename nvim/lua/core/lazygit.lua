local trust = require("core.trust")
local user = require("user.settings")

local M = {}

local pending

function M.edit(path, line)
  pending = { path = path, line = line }
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local buf = vim.api.nvim_win_get_buf(win)
    if vim.bo[buf].filetype == "lazygit" and vim.bo[buf].channel > 0 then
      vim.api.nvim_chan_send(vim.bo[buf].channel, "q")
    end
  end
  return ""
end

function M.edit_hex(hex, line)
  if type(hex) ~= "string" or #hex % 2 ~= 0 or hex:find("%X") then
    return ""
  end
  local names = hex:gsub("%x%x", function(byte)
    return string.char(tonumber(byte, 16))
  end)
  local path = names:match("^[^%z]+")
  if not path or path:match("^%a[%w+.-]*:") then
    return ""
  end
  return M.edit(vim.fn.fnamemodify(path, ":p"), line)
end

local function open_pending()
  if not pending then
    return
  end
  local target = pending
  pending = nil
  vim.cmd.edit(vim.fn.fnameescape(target.path))
  if target.line then
    pcall(vim.api.nvim_win_set_cursor, 0, { target.line, 0 })
  end
end

local function config_files()
  local files = {}
  local own = vim.fs.joinpath(
    vim.env.XDG_CONFIG_HOME or vim.fs.normalize("~/.config"),
    "lazygit",
    "config.yml"
  )
  for _, file in ipairs({ own, vim.fs.joinpath(vim.fn.stdpath("config"), "lazygit.yml") }) do
    if vim.uv.fs_stat(file) then
      files[#files + 1] = file
    end
  end
  return files
end

local function git_output(args, opts)
  opts = opts or {}
  local env = vim.fn.environ()
  env.GIT_CONFIG = nil
  for _, name in ipairs(opts.clear or {}) do
    env[name] = nil
  end
  local ok, job = pcall(
    vim.system,
    vim.list_extend({ "git", "-c", "core.fsmonitor=false" }, args),
    { text = true, env = env, clear_env = true }
  )
  if not ok then
    return nil, nil
  end
  local result = job:wait(opts.timeout or 2000)
  if not result then
    return nil, nil
  end
  return result.code == 0 and result.stdout or nil, result.code
end

local RISKY_SECTIONS = {
  credential = true,
  diff = true,
  difftool = true,
  filter = true,
  gpg = true,
  http = true,
  include = true,
  includeif = true,
  interactive = true,
  merge = true,
  mergetool = true,
  pager = true,
  protocol = true,
  sequence = true,
  trailer = true,
  uploadpack = true,
  url = true,
}

local RISKY_CORE = {
  alternaterefscommand = true,
  askpass = true,
  attributesfile = true,
  editor = true,
  fsmonitor = true,
  gitproxy = true,
  hookspath = true,
  pager = true,
  sshcommand = true,
}

local RISKY_REMOTE = { proxy = true, receivepack = true, uploadpack = true, vcs = true }

local function runs_commands(key)
  local section, rest = key:match("^([^.]+)%.(.+)$")
  if not section then
    return false
  end
  if section == "core" then
    return RISKY_CORE[rest] == true
  end
  if section == "remote" then
    return RISKY_REMOTE[rest:match("([^.]+)$")] == true
  end
  if section == "submodule" then
    return rest:match("([^.]+)$") == "update"
  end
  return RISKY_SECTIONS[section] == true
end

local function real_path(path)
  local done, rest, i, links = "/", vim.split(path, "/", { trimempty = true }), 1, 0
  while i <= #rest do
    local part = rest[i]
    i = i + 1
    if part == ".." then
      done = vim.fs.dirname(done)
    elseif part ~= "." then
      local next = vim.fs.joinpath(done, part)
      if next == "/proc" or next:find("^/proc/") then
        return nil
      end
      local stat = vim.uv.fs_lstat(next)
      if not stat then
        return nil
      end
      if stat.type == "link" then
        local target = vim.uv.fs_readlink(next)
        links = links + 1
        if not target or links > 40 then
          return nil
        end
        rest = vim.list_extend(vim.split(target, "/", { trimempty = true }), rest, i)
        i = 1
        if target:find("^/") then
          done = "/"
        end
      else
        done = next
      end
    end
  end
  return done
end

local MAX_DEPTH = 8

local function in_work_tree(path, top)
  local prefix = top == "/" and top or top .. "/"
  if not vim.startswith(path, prefix) then
    return false
  end
  local inside = path:sub(#prefix + 1)
  return inside ~= ".git" and not inside:find("^%.git/")
end

local REPOSITORY_ENV = {
  "GIT_ALTERNATE_OBJECT_DIRECTORIES",
  "GIT_COMMON_DIR",
  "GIT_DIR",
  "GIT_GRAFT_FILE",
  "GIT_IMPLICIT_WORK_TREE",
  "GIT_INDEX_FILE",
  "GIT_NO_REPLACE_OBJECTS",
  "GIT_OBJECT_DIRECTORY",
  "GIT_PREFIX",
  "GIT_REPLACE_REF_BASE",
  "GIT_SHALLOW_FILE",
  "GIT_WORK_TREE",
}

local MAX_SCANS = 256
local SCAN_BUDGET_MS = 10000

local function resolve_setting(value, base)
  if value:find("^~/") then
    return vim.fs.joinpath(vim.uv.os_homedir(), value:sub(3))
  end
  if value:find("^~") or value:find("^%%%(prefix%)/") then
    return nil
  end
  return value:find("^/") and value or vim.fs.joinpath(base, value)
end

local function over_budget(state)
  return vim.uv.hrtime() / 1e6 >= state.deadline
    and ("reading the repository and its submodules took over %d s"):format(SCAN_BUDGET_MS / 1000)
end

local function submodule_names(git, dir)
  local names = {}
  if not vim.uv.fs_lstat(vim.fs.joinpath(dir, ".gitmodules")) then
    return names
  end
  local listing, code =
    git({ "config", "-f", ".gitmodules", "-z", "--get-regexp", "^submodule\\..*\\.path$" })
  if code ~= 0 and code ~= 1 then
    return nil
  end
  for record in vim.gsplit(listing or "", "\0", { plain = true }) do
    local name, path = record:match("^submodule%.(.*)%.path\n(.*)$")
    if name then
      names[path] = name
    end
  end
  return names
end

local function add(state, files, path)
  if path and not state.listed[path] then
    state.listed[path] = true
    if vim.uv.fs_lstat(path) then
      files[#files + 1] = path
    end
  end
  return #files > user.trust.max_files
    and ("more than trust.max_files (%d) files to check"):format(user.trust.max_files)
end

local function settled_path(path)
  local rest, probe = {}, path
  while probe ~= "/" and not real_path(probe) do
    table.insert(rest, 1, vim.fs.basename(probe))
    probe = vim.fs.dirname(probe)
  end
  local base = real_path(probe)
  return base and (#rest > 0 and vim.fs.joinpath(base, unpack(rest)) or base)
end

local function in_checkout(path, top)
  local prefix = top == "/" and top or top .. "/"
  return vim.startswith(path, prefix) and not ("/" .. path:sub(#prefix + 1) .. "/"):find("/%.git/")
end

local function check_module_config(file, root, top, state)
  local dir = vim.fs.dirname(file)
  local left = state.deadline - vim.uv.hrtime() / 1e6
  local listing = left > 0
    and git_output({
      "-C",
      dir,
      "config",
      "-f",
      vim.fs.basename(file),
      "--includes",
      "--show-origin",
      "-z",
      "--list",
    }, { clear = REPOSITORY_ENV, timeout = math.min(2000, math.ceil(left)) })
  if over_budget(state) then
    return over_budget(state)
  end
  if not listing then
    return "git could not read " .. file
  end
  local fields = vim.split(listing, "\0", { plain = true })
  for i = 1, #fields - 1, 2 do
    local origin = fields[i]:match("^file:(.+)$")
    local key, value = fields[i + 1]:match("^([^\n]*)\n?(.*)$")
    key = key:lower()
    origin = origin and real_path(origin:find("^/") and origin or vim.fs.joinpath(dir, origin))
    if not origin or not vim.startswith(origin, root .. "/") then
      return ("%s includes a file outside %s"):format(file, root)
    end
    if key:find("^includeif%.") or key == "core.hookspath" then
      return ("%s sets %s"):format(file, key)
    end
    if key == "include.path" then
      local target = resolve_setting(value, vim.fs.dirname(origin))
      target = target and settled_path(vim.fs.normalize(target, { expand_env = false }))
      if not target or not vim.startswith(target, root .. "/") then
        return ("%s includes a file outside %s"):format(file, root)
      end
    end
    if key == "core.worktree" then
      local tree = value:find("^/") and value or vim.fs.joinpath(dir, value)
      tree = settled_path(vim.fs.normalize(tree, { expand_env = false }))
      if not tree or not in_checkout(tree, top) then
        return ("%s points core.worktree outside the work tree"):format(file)
      end
    end
  end
end

local function walk_modules(root, top, state)
  local stat = vim.uv.fs_lstat(root)
  if not stat then
    return
  end
  local real = stat.type == "directory" and real_path(root)
  if not real then
    return root .. " is not a plain folder"
  end
  local pending, kinds = { real }, {}
  while #pending > 0 do
    local dir = table.remove(pending)
    local kind = kinds[dir]
    local handle = vim.uv.fs_scandir(dir)
    if not handle then
      return dir .. " cannot be read"
    end
    while true do
      local name = vim.uv.fs_scandir_next(handle)
      if not name then
        break
      end
      local path = vim.fs.joinpath(dir, name)
      state.visited = state.visited + 1
      if state.visited % 1000 == 0 and over_budget(state) then
        return over_budget(state)
      end
      local object = not state.commons[path]
        and (
          kind == "objects" and (name:find("^%x%x$") or name == "pack")
          or kind == "loose" and name:find("^%x+$")
          or kind == "pack" and name:find("^pack%-%x+%.%w+$")
        )
      if object then
        local entry = vim.uv.fs_lstat(path)
        if not entry or entry.type ~= (kind == "objects" and "directory" or "file") then
          return path .. " is a link or a special file"
        end
        if kind == "objects" then
          kinds[path] = name == "pack" and "pack" or "loose"
          pending[#pending + 1] = path
        end
      elseif not state.commons[path] then
        local entry = vim.uv.fs_lstat(path)
        if not entry or entry.type ~= "file" and entry.type ~= "directory" then
          return path .. " is a link or a special file"
        end
        if name == "commondir" or name == "gitdir" or name:find("%.lock$") then
          return ("%s points git elsewhere or is locked"):format(path)
        end
        if entry.type == "directory" then
          kinds[path] = name == "objects"
              and vim.uv.fs_lstat(vim.fs.joinpath(dir, "HEAD"))
              and "objects"
            or nil
          pending[#pending + 1] = path
        else
          state.entries = state.entries + 1
          if state.entries > user.trust.max_files then
            return ("more than trust.max_files (%d) files under %s"):format(
              user.trust.max_files,
              root
            )
          end
          state.manifest[#state.manifest + 1] = table.concat({
            ("%q"):format(path),
            entry.mode,
            entry.ino,
            entry.size,
            entry.mtime.sec,
            entry.mtime.nsec,
            entry.ctime.sec,
            entry.ctime.nsec,
          }, " ")
          state.reused[vim.fs.joinpath(real, path:sub(#real + 2):match("^[^/]+"))] = true
          if name == "config" or name == "config.worktree" then
            local refused = check_module_config(path, real, top, state)
            if refused then
              return refused
            end
          end
        end
      end
    end
  end
  return over_budget(state) or nil
end

local function scan(dir, files, moving, depth, state)
  if depth > MAX_DEPTH then
    return ("submodules nest deeper than %d levels"):format(MAX_DEPTH)
  end
  state.scans = state.scans + 1
  if state.scans > MAX_SCANS then
    return ("more than %d repositories and submodules"):format(MAX_SCANS)
  end
  local clear = depth > 0 and REPOSITORY_ENV or nil
  local function git(args, timeout)
    local left = state.deadline - vim.uv.hrtime() / 1e6
    if left <= 0 then
      return nil
    end
    return git_output(
      vim.list_extend({ "-C", dir }, args),
      { clear = clear, timeout = math.min(timeout or 2000, math.ceil(left)) }
    )
  end
  local listing = git({ "config", "--includes", "--show-scope", "--show-origin", "-z", "--list" })
  local common = git({ "rev-parse", "--path-format=absolute", "--git-common-dir" })
  local hooks = git({ "rev-parse", "--path-format=absolute", "--git-path", "hooks" })
  local git_dir = git({ "rev-parse", "--absolute-git-dir" })
  git_dir = git_dir and git_dir:gsub("\n$", "")
  common = common and common:gsub("\n$", "")
  hooks = hooks and hooks:gsub("\n$", "")
  local index = git({ "ls-files", "--stage", "-z" }, 10000)
  local top = real_path(dir)
  if over_budget(state) then
    return over_budget(state)
  end
  if
    not listing
    or not hooks
    or not index
    or not top
    or not common
    or common:find("\n", 1, true)
    or not common:find("^/")
    or not git_dir
    or git_dir:find("\n", 1, true)
    or not git_dir:find("^/")
  then
    return "git could not describe " .. dir
  end
  state.seen[top] = true
  state.gitdirs[real_path(git_dir) or git_dir] = true
  if depth > 0 and real_path(git_dir) and real_path(git_dir) == real_path(common) then
    state.commons[real_path(git_dir)] = true
  end
  local base = vim.fs.normalize(dir, { expand_env = false })
  local function add_parents(start)
    for parent in vim.fs.parents(start) do
      local refused = add(state, files, vim.fs.joinpath(parent, ".lazygit.yml"))
      if refused then
        return refused
      end
    end
  end
  if depth > 0 then
    local refused = add(state, files, vim.fs.joinpath(common, "lazygit.yml"))
      or add_parents(base)
      or add_parents(top)
    if refused then
      return refused
    end
  end
  local roots = vim.list_extend({ top, base }, state.roots)
  local function note(path)
    if not moving or not path then
      return
    end
    for _, form in ipairs({ vim.fs.normalize(path, { expand_env = false }), real_path(path) }) do
      local own = false
      for _, root in ipairs(roots) do
        local git = vim.fs.joinpath(root, ".git")
        own = own or form == git or vim.startswith(form, git .. "/")
      end
      for _, root in ipairs(roots) do
        if not own and in_work_tree(form, root) then
          moving[form] = true
        end
      end
    end
  end
  local origins, risky = {}, false
  local fields = vim.split(listing, "\0", { plain = true })
  for i = 1, #fields - 2, 3 do
    local scope, origin, entry = fields[i], fields[i + 1], fields[i + 2]
    if scope == "local" or scope == "worktree" then
      local path = origin:match("^file:(.+)$")
      if not path then
        return "git could not describe " .. dir
      end
      local key, value = entry:match("^([^\n]*)\n?(.*)$")
      key = key:lower()
      if key:find("^includeif%.") then
        return ("%s has a conditional include (%s)"):format(path, key)
      end
      path = path:find("^/") and path or vim.fs.joinpath(dir, path)
      local real = real_path(path)
      if not real then
        return path .. " cannot be resolved"
      end
      origins[real] = true
      note(path)
      if key == "include.path" then
        note(resolve_setting(value, vim.fs.dirname(path)))
      elseif key == "core.hookspath" then
        note(resolve_setting(value, dir))
      end
      risky = risky or runs_commands(key)
    end
  end
  if risky then
    for origin in vim.spairs(origins) do
      local refused = add(state, files, origin)
      if refused then
        return refused
      end
    end
  end
  note(hooks)
  if vim.uv.fs_stat(hooks) then
    local entries = 0
    for name in vim.fs.dir(hooks) do
      entries = entries + 1
      if entries % 1000 == 0 and over_budget(state) then
        return over_budget(state)
      end
      local path = vim.fs.joinpath(hooks, name)
      if not name:match("%.sample$") and vim.fn.executable(path) == 1 then
        local refused = add(state, files, path)
        if refused then
          return refused
        end
      end
    end
  end
  local outer = state.roots
  state.roots = roots
  local records, names = 0, nil
  for record in vim.gsplit(index, "\0", { plain = true }) do
    records = records + 1
    if records % 1000 == 0 and over_budget(state) then
      return over_budget(state)
    end
    local link = record:sub(1, 7) == "160000 " and record:match("^160000 %x+ %d+\t(.+)$")
    local sub = link and vim.fs.normalize(vim.fs.joinpath(dir, link), { expand_env = false })
    local populated = sub and vim.uv.fs_lstat(vim.fs.joinpath(sub, ".git"))
    if sub and not populated then
      names = names or submodule_names(git, dir)
      if not names then
        return "git could not read " .. vim.fs.joinpath(dir, ".gitmodules")
      end
      local refused = add_parents(sub)
        or add(state, files, vim.fs.joinpath(common, "modules", link, "lazygit.yml"))
        or names[link]
          and add(state, files, vim.fs.joinpath(common, "modules", names[link], "lazygit.yml"))
      if refused then
        return refused
      end
    end
    local real = populated and real_path(sub)
    if populated and not real then
      return "git could not describe " .. sub
    end
    if real and not state.seen[real] then
      local refused = scan(sub, files, moving, depth + 1, state)
      if refused then
        return refused
      end
    end
  end
  state.roots = outer
  local refused = walk_modules(vim.fs.joinpath(git_dir, "modules"), top, state)
  if refused then
    return refused
  end
  local listed = real_path(common) or common
  if state.worktree_lists[listed] then
    return over_budget(state) or nil
  end
  state.worktree_lists[listed] = true
  local worktrees = git({ "worktree", "list", "--porcelain", "-z" })
  if not worktrees then
    return over_budget(state) or "git could not describe " .. dir
  end
  local others = {}
  for _, field in ipairs(vim.split(worktrees, "\0", { plain = true })) do
    local path = field:match("^worktree (.+)$")
    if path then
      others[#others + 1] = { path = path }
    elseif #others > 0 and field == "bare" then
      others[#others].skip = true
    end
  end
  local function probe(path, args)
    local left = state.deadline - vim.uv.hrtime() / 1e6
    local out, code = git_output(
      vim.list_extend({ "-C", path, "rev-parse" }, args),
      { clear = REPOSITORY_ENV, timeout = math.max(1, math.min(2000, math.ceil(left))) }
    )
    out = out and out:gsub("\n$", "")
    if out and (out:find("\n", 1, true) or not out:find("^/")) then
      out = nil
    end
    return out, code
  end
  local function walk_worktrees()
    for _, other in ipairs(others) do
      if not other.skip and vim.uv.fs_lstat(other.path) then
        local real = other.path:find("^/") and real_path(other.path)
        if not real then
          return "the worktree " .. other.path .. " cannot be resolved"
        end
        local own, code
        if not state.seen[real] then
          own, code = probe(other.path, { "--absolute-git-dir" })
        end
        local real_own = own and real_path(own)
        if not state.seen[real] and code ~= 128 and not state.gitdirs[real_own or ""] then
          local tree = real_own and probe(other.path, { "--show-toplevel" })
          local seen = tree and probe(tree, { "--absolute-git-dir" })
          if not (seen and real_path(tree) and real_path(seen) == real_own) then
            return over_budget(state)
              or ("the worktree %s is not one work tree git can describe"):format(other.path)
          end
          local refused = scan(tree, files, moving, depth + 1, state)
          if refused then
            return refused
          end
        end
      end
    end
  end
  state.roots = roots
  refused = walk_worktrees()
  state.roots = outer
  return refused or over_budget(state) or nil
end

local function repo_files()
  local common, code = git_output({ "rev-parse", "--path-format=absolute", "--git-common-dir" })
  if code == 128 then
    return {}, nil, {}, {}, ""
  end
  if not common then
    return nil
  end
  common = common:gsub("\n$", "")
  local worktrees = git_output({ "worktree", "list", "--porcelain", "-z" })
  local main = worktrees and worktrees:match("^worktree ([^%z]+)%z")
  local tree = git_output({ "rev-parse", "--show-toplevel" })
  local top = tree and tree:gsub("\n$", "") or common
  if common:find("\n", 1, true) or not common:find("^/") or not main then
    return nil
  end
  local state = {
    scans = 0,
    seen = {},
    roots = {},
    listed = {},
    commons = {},
    gitdirs = {},
    worktree_lists = {},
    entries = 0,
    visited = 0,
    manifest = {},
    reused = {},
    deadline = vim.uv.hrtime() / 1e6 + SCAN_BUDGET_MS,
  }
  local files = {}
  add(state, files, vim.fs.joinpath(common, "lazygit.yml"))
  for dir in vim.fs.parents(main) do
    add(state, files, vim.fs.joinpath(dir, ".lazygit.yml"))
  end
  local moving = tree and {} or nil
  local refused = scan(top, files, moving, 0, state)
  if refused then
    return nil, refused
  end
  local inside = vim.tbl_keys(moving or {})
  table.sort(inside)
  local reused = vim.tbl_keys(state.reused)
  table.sort(reused)
  table.sort(state.manifest)
  return files, main, inside, reused, table.concat(state.manifest, "\n")
end

local function geometry()
  local scale = user.git.lazygit_scale
  local height = math.ceil(vim.o.lines * scale) - 1
  local width = math.ceil(vim.o.columns * scale)
  return {
    relative = "editor",
    row = (vim.o.lines - height) / 2,
    col = (vim.o.columns - width) / 2,
    width = width,
    height = height,
  }
end

function M.open(args)
  if vim.fn.executable("lazygit") == 0 then
    vim.notify("lazygit is not installed", vim.log.levels.WARN)
    return
  end
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "lazygit" then
      vim.api.nvim_set_current_win(win)
      vim.cmd.startinsert()
      return
    end
  end
  local files, main, inside, reused, manifest = repo_files()
  if not files then
    vim.notify(
      "Lazygit not started: " .. vim.fn.strtrans(main or "git could not describe the repository"),
      vim.log.levels.WARN
    )
    return
  end
  for _, file in ipairs(files) do
    local real = real_path(file)
    local stat = real and vim.uv.fs_stat(real)
    if not stat or stat.type ~= "file" or stat.size > 64 * 1024 * 1024 then
      vim.notify(
        ("Lazygit not started: %s is not a regular file of at most 64 MB"):format(
          vim.fn.strtrans(file)
        ),
        vim.log.levels.WARN
      )
      return
    end
  end
  local moving = #inside > 0
      and (" Its work tree holds hooks or git configs (%s): a branch switched inside lazygit replaces them unasked."):format(
        table.concat(vim.tbl_map(vim.fn.strtrans, inside), ", ")
      )
    or ""
  local kept = #reused > 0
      and (" It keeps the git directories of submodules not checked out (%s), whose hooks and settings a submodule update inside lazygit runs."):format(
        table.concat(vim.tbl_map(vim.fn.strtrans, reused), ", ")
      )
    or ""
  local allowed, reason = true, nil
  if #files > 0 or #reused > 0 then
    allowed, reason = trust.approve(
      "lazygit:" .. main,
      files,
      "Repository " .. main,
      (
        #files > 0
          and ("has %d git config, hook or lazygit file(s) that make lazygit's git run commands.%s%s"):format(
            #files,
            kept,
            moving
          )
        or ("needs a decision.%s%s"):format(kept, moving)
      ),
      manifest
    )
  end
  if not allowed then
    vim.notify(
      "Lazygit not started: "
        .. (reason or "the repository's git settings are not allowed (:ProjectTrust)"),
      vim.log.levels.WARN
    )
    return
  end
  if #inside > 0 then
    vim.notify("lazygit:" .. moving, vim.log.levels.WARN)
  end
  local previous = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_create_buf(false, true)
  local win = vim.api.nvim_open_win(
    buf,
    true,
    vim.tbl_extend("force", geometry(), {
      style = "minimal",
      border = user.git.lazygit_scale < 1 and user.ui.border or "none",
    })
  )
  vim.bo[buf].filetype = "lazygit"
  vim.bo[buf].bufhidden = "wipe"
  vim.api.nvim_set_hl(0, "LazyGitBorder", { link = "Normal", default = true })
  vim.api.nvim_set_hl(0, "LazyGitFloat", { link = "Normal", default = true })
  vim.wo[win].winhighlight = "FloatBorder:LazyGitBorder,NormalFloat:LazyGitFloat"
  vim.wo[win].winblend = 0
  local group = vim.api.nvim_create_augroup("myconfig.lazygit." .. buf, { clear = true })
  vim.api.nvim_create_autocmd("VimResized", {
    group = group,
    callback = function()
      if vim.api.nvim_win_is_valid(win) then
        vim.api.nvim_win_set_config(win, geometry())
      end
    end,
  })
  local cmd = vim.list_extend({ "lazygit" }, args or {})
  local files = config_files()
  if #files > 0 then
    vim.list_extend(cmd, { "-ucf", table.concat(files, ",") })
  end
  vim.fn.jobstart(cmd, {
    term = true,
    on_exit = function(_, code)
      vim.api.nvim_del_augroup_by_id(group)
      if vim.api.nvim_win_is_valid(win) then
        vim.api.nvim_win_close(win, true)
      end
      if vim.api.nvim_win_is_valid(previous) then
        vim.api.nvim_set_current_win(previous)
      end
      vim.cmd("silent! checktime")
      if code ~= 0 then
        pending = nil
        vim.notify(
          ("lazygit exited with code %d; no file opened"):format(code),
          vim.log.levels.WARN
        )
        return
      end
      open_pending()
    end,
  })
  vim.cmd.startinsert()
end

return M
