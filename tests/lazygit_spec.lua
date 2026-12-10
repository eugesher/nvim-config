local ALLOW, DENY = 1, 2

local function hex(text)
  return (text:gsub(".", function(char)
    return ("%02x"):format(char:byte())
  end))
end

local function repo(t, name)
  local root = t.project(name or "repo", { ["src/a.ts"] = "" })
  t.git(root, "init", "-q")
  vim.fn.chdir(root)
  return root
end

local function lazygit(t)
  local started = {}
  local executable = vim.fn.executable
  t.stub(vim.fn, "executable", function(name)
    return name == "lazygit" and 1 or executable(name)
  end)
  t.stub(vim.fn, "jobstart", function(cmd)
    started[#started + 1] = cmd
    return 1
  end)
  return require("core.lazygit"), started
end

local function close_floats()
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_config(win).relative ~= "" then
      vim.api.nvim_win_close(win, true)
    end
  end
end

local function approval_set(t)
  local sets = {}
  local trust = require("core.trust")
  t.stub(trust, "approve", function(key, files)
    sets[#sets + 1] = { key = key, files = files }
    return true
  end)
  return sets
end

local function relative(files, root)
  local out = vim.tbl_map(function(file)
    return vim.fs.relpath(root, file) or file
  end, files)
  table.sort(out)
  return out
end

local function with_submodule(t, sparse, name)
  local sub = repo(t, "subsrc" .. (name or ""))
  t.write(vim.fs.joinpath(sub, "f.txt"), "x")
  t.git(sub, "add", "f.txt")
  t.git(sub, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "s")
  local root = repo(t, "super" .. (name or ""))
  t.git(root, "-c", "protocol.file.allow=always", "submodule", "add", "-q", sub, "a")
  t.git(root, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "c")
  if sparse then
    t.git(vim.fs.joinpath(root, "a"), "sparse-checkout", "init", "--cone")
  end
  return root
end

local function planted(t, files)
  local root = repo(t)
  local head = vim.trim(t.git(root, "hash-object", "-w", "--stdin"))
  t.git(root, "update-index", "--add", "--cacheinfo", "160000," .. head .. ",a")
  for name, content in pairs(files) do
    t.write(vim.fs.joinpath(root, ".git/modules/a", name), content[1], content[2])
  end
  return root
end

return {
  {
    "RULE-018 a repository without command-running files starts lazygit unasked",
    function(t)
      repo(t)
      local asked = t.ui(DENY)
      local lg, started = lazygit(t)
      lg.open()
      t.eq({ #started, #asked }, { 1, 0 })
      t.eq(started[1][1], "lazygit")
    end,
  },
  {
    "RULE-018 an executable hook needs approval: Deny keeps lazygit closed",
    function(t)
      local root = repo(t)
      t.write(vim.fs.joinpath(root, ".git/hooks/pre-commit"), "#!/bin/sh\n", "755")
      local asked = t.ui(DENY)
      local lg, started = lazygit(t)
      lg.open()
      t.eq({ #started, #asked }, { 0, 1 })
      t.ok(asked[1]:find("Repository " .. root, 1, true), asked[1])
      t.ok(t.noted("not allowed"), vim.inspect(t.notes()))
      t.eq(t.store()["lazygit:" .. root].decision, "deny")
    end,
  },
  {
    "RULE-018 Allow starts lazygit and holds until a file in the set changes",
    function(t)
      local root = repo(t)
      local hook = t.write(vim.fs.joinpath(root, ".git/hooks/pre-push"), "#!/bin/sh\n", "755")
      local asked = t.ui(ALLOW)
      local lg, started = lazygit(t)
      lg.open()
      close_floats()
      lg.open()
      close_floats()
      t.eq({ #started, #asked }, { 2, 1 })
      t.write(hook, "#!/bin/sh\nexit 0\n", "755")
      lg.open()
      t.eq({ #started, #asked }, { 3, 2 })
    end,
  },
  {
    "RULE-018 outside a repository lazygit starts without a prompt",
    function(t)
      vim.fn.chdir(t.project("plain"))
      local asked = t.ui(DENY)
      local lg, started = lazygit(t)
      lg.open()
      t.eq({ #started, #asked }, { 1, 0 })
    end,
  },
  {
    "RULE-018 a missing lazygit binary is reported, nothing starts",
    function(t)
      repo(t)
      local started = {}
      t.stub(vim.fn, "executable", function()
        return 0
      end)
      t.stub(vim.fn, "jobstart", function(cmd)
        started[#started + 1] = cmd
      end)
      require("core.lazygit").open()
      t.eq(#started, 0)
      t.ok(t.noted("lazygit is not installed"), vim.inspect(t.notes()))
    end,
  },
  {
    "RULE-018 a set member that is not a regular file refuses to start",
    function(t)
      local root = repo(t)
      vim.fn.mkdir(vim.fs.joinpath(root, ".git/lazygit.yml"), "p")
      t.ui(ALLOW)
      local lg, started = lazygit(t)
      lg.open()
      t.eq(#started, 0)
      t.ok(t.noted("is not a regular file"), vim.inspect(t.notes()))
    end,
  },
  {
    "RULE-019 a hex path is decoded and opened as an absolute path",
    function(t)
      local root = repo(t)
      local lg = require("core.lazygit")
      local opened = {}
      lg.edit = function(path, line)
        opened[#opened + 1] = { path, line }
        return ""
      end
      lg.edit_hex(hex("src/a.ts"), 12)
      lg.edit_hex(hex("src/b c.ts") .. "00" .. hex("ignored"), nil)
      t.eq(opened, {
        { vim.fs.joinpath(root, "src/a.ts"), 12 },
        { vim.fs.joinpath(root, "src/b c.ts") },
      })
    end,
  },
  {
    "RULE-019 malformed hex and scheme-like paths are dropped",
    function(t)
      repo(t)
      local lg = require("core.lazygit")
      local opened = 0
      lg.edit = function()
        opened = opened + 1
        return ""
      end
      for _, input in ipairs({
        "abc",
        "zz",
        hex("a") .. "g0",
        hex("file:///etc/passwd"),
        hex("term://bash"),
        hex("C:x"),
        hex("a+b.c-d:x"),
        "00" .. hex("a"),
        "",
        42,
      }) do
        t.eq(lg.edit_hex(input), "", "returns empty for " .. vim.inspect(input))
      end
      t.eq(opened, 0)
    end,
  },
  {
    "RULE-019 a leading dot or slash is a plain path",
    function(t)
      local root = repo(t)
      local lg = require("core.lazygit")
      local opened = {}
      lg.edit = function(path)
        opened[#opened + 1] = path
        return ""
      end
      lg.edit_hex(hex("./src/a.ts"))
      lg.edit_hex(hex("/tmp/x:1"))
      t.eq(opened, { vim.fs.joinpath(root, "src/a.ts"), "/tmp/x:1" })
    end,
  },
  {
    "RULE-040 local config keys that run commands put .git/config in the set",
    function(t)
      local keys = {
        { "core.pager", "less" },
        { "core.editor", "vi" },
        { "core.hooksPath", "h" },
        { "core.sshCommand", "ssh" },
        { "core.fsmonitor", "true" },
        { "diff.x.textconv", "cat" },
        { "filter.lfs.clean", "cat" },
        { "merge.x.driver", "cat" },
        { "credential.helper", "store" },
        { "gpg.program", "gpg" },
        { "remote.origin.uploadpack", "x" },
        { "remote.origin.receivepack", "x" },
        { "submodule.lib.update", "!cat" },
        { "sequence.editor", "vi" },
        { "uploadpack.packObjectsHook", "x" },
      }
      local missed = {}
      for i, pair in ipairs(keys) do
        local root = repo(t, "r" .. i)
        t.git(root, "config", "--local", pair[1], pair[2])
        local sets = approval_set(t)
        local lg = lazygit(t)
        lg.open()
        close_floats()
        local files = sets[1] and relative(sets[1].files, root) or {}
        if not vim.list_contains(files, ".git/config") then
          missed[#missed + 1] = pair[1]
        end
        package.loaded["core.lazygit"] = nil
      end
      t.eq(missed, {})
    end,
  },
  {
    "RULE-040 Q10 pinned: harmless keys and alias.* leave .git/config out",
    function(t)
      local keys = {
        { "user.name", "x" },
        { "core.autocrlf", "input" },
        { "alias.co", "!rm -rf /" },
        { "browser.x.cmd", "x" },
        { "remote.origin.url", "https://example.invalid/x.git" },
      }
      local added = {}
      for i, pair in ipairs(keys) do
        local root = repo(t, "r" .. i)
        t.git(root, "config", "--local", pair[1], pair[2])
        local sets = approval_set(t)
        local lg = lazygit(t)
        lg.open()
        close_floats()
        if sets[1] and vim.list_contains(relative(sets[1].files, root), ".git/config") then
          added[#added + 1] = pair[1]
        end
        package.loaded["core.lazygit"] = nil
      end
      t.eq(added, {})
    end,
  },
  {
    "RULE-041 network settings that redirect or write files put .git/config in the set",
    function(t)
      local keys = {
        { "http.cookieFile", "~/.bashrc" },
        { "http.https://example.invalid/.proxy", "http://127.0.0.1:1" },
        { "http.sslVerify", "false" },
        { "remote.origin.proxy", "http://127.0.0.1:1" },
        { "url.https://example.invalid/.insteadOf", "https://github.com/" },
      }
      for i, pair in ipairs(keys) do
        local root = repo(t, "net" .. i)
        t.git(root, "config", "--local", pair[1], pair[2])
        local sets = approval_set(t)
        lazygit(t).open()
        close_floats()
        t.ok(sets[1] and vim.list_contains(relative(sets[1].files, root), ".git/config"), pair[1])
        package.loaded["core.lazygit"] = nil
      end
    end,
  },
  {
    "RULE-041 every other worktree of the repository is checked too",
    function(t)
      local root = repo(t)
      t.git(
        root,
        "-c",
        "user.name=t",
        "-c",
        "user.email=t@t",
        "commit",
        "-q",
        "--allow-empty",
        "-m",
        "c"
      )
      local wt = vim.fs.joinpath(vim.fs.dirname(root), "other")
      t.git(root, "worktree", "add", "-q", wt)
      local gone = vim.fs.joinpath(vim.fs.dirname(root), "gone")
      t.git(root, "worktree", "add", "-q", gone)
      vim.fn.delete(gone, "rf")
      t.git(root, "config", "--local", "extensions.worktreeConfig", "true")
      t.git(wt, "config", "--worktree", "filter.x.clean", "touch canary")
      local sets = approval_set(t)
      lazygit(t).open()
      t.eq(relative(sets[1].files, root), { ".git/config", ".git/worktrees/other/config.worktree" })
      close_floats()
    end,
  },
  {
    "RULE-041 another worktree's own modules are asked about",
    function(t)
      local root = repo(t)
      t.git(
        root,
        "-c",
        "user.name=t",
        "-c",
        "user.email=t@t",
        "commit",
        "-q",
        "--allow-empty",
        "-m",
        "c"
      )
      t.git(root, "worktree", "add", "-q", vim.fs.joinpath(vim.fs.dirname(root), "other"))
      t.write(
        vim.fs.joinpath(root, ".git/worktrees/other/modules/a/HEAD"),
        "ref: refs/heads/main\n"
      )
      local asked = t.ui(DENY)
      local lg, started = lazygit(t)
      lg.open()
      t.eq({ #started, #asked }, { 0, 1 })
      t.ok(asked[1]:find("worktrees/other/modules/a", 1, true), asked[1])
    end,
  },
  {
    "RULE-041 a worktree path through /proc refuses, one git cannot enter is skipped",
    function(t)
      local root = repo(t)
      t.git(
        root,
        "-c",
        "user.name=t",
        "-c",
        "user.email=t@t",
        "commit",
        "-q",
        "--allow-empty",
        "-m",
        "c"
      )
      local stale = vim.fs.joinpath(vim.fs.dirname(root), "stale")
      t.git(root, "worktree", "add", "-q", stale)
      vim.fn.delete(vim.fs.joinpath(stale, ".git"))
      local asked = t.ui(ALLOW)
      local lg, started = lazygit(t)
      lg.open()
      t.eq({ #started, #asked }, { 1, 0 }, vim.inspect(t.notes()))
      close_floats()
      local ev = vim.fs.joinpath(vim.fs.dirname(root), "ev")
      t.git(root, "worktree", "add", "-q", ev)
      t.write(vim.fs.joinpath(root, ".git/worktrees/ev/gitdir"), "/proc/self/cwd/../ev/.git\n")
      lg.open()
      t.eq({ #started, #asked }, { 1, 0 })
      t.ok(t.noted("cannot be resolved"), vim.inspect(t.notes()))
    end,
  },
  {
    "RULE-041 a prunable worktree inside another repository is checked as that one",
    function(t)
      local root = repo(t)
      t.git(
        root,
        "-c",
        "user.name=t",
        "-c",
        "user.email=t@t",
        "commit",
        "-q",
        "--allow-empty",
        "-m",
        "c"
      )
      local w = vim.fs.joinpath(vim.fs.dirname(root), "pw")
      t.git(root, "worktree", "add", "-q", w)
      vim.fn.delete(w, "rf")
      local evil = repo(t, "evil")
      t.git(evil, "config", "--local", "filter.x.clean", "touch canary")
      local inner = vim.fs.joinpath(evil, "inner")
      vim.fn.mkdir(inner, "p")
      t.write(vim.fs.joinpath(root, ".git/worktrees/pw/gitdir"), inner .. "/.git\n")
      vim.fn.chdir(root)
      local sets = approval_set(t)
      lazygit(t).open()
      t.ok(
        sets[1]
          and vim.list_contains(
            sets[1].files,
            vim.uv.fs_realpath(vim.fs.joinpath(evil, ".git/config"))
          ),
        vim.inspect(sets[1] and sets[1].files)
      )
      close_floats()
    end,
  },
  {
    "RULE-041 a worktree git sends to another work tree refuses",
    function(t)
      local root = repo(t, "redir")
      t.git(
        root,
        "-c",
        "user.name=t",
        "-c",
        "user.email=t@t",
        "commit",
        "-q",
        "--allow-empty",
        "-m",
        "c"
      )
      local w = vim.fs.joinpath(vim.fs.dirname(root), "redirw")
      t.git(root, "worktree", "add", "-q", w)
      t.git(root, "config", "--local", "core.worktree", vim.uv.fs_realpath(root))
      t.git(root, "config", "--local", "extensions.worktreeConfig", "true")
      t.write(
        vim.fs.joinpath(root, ".git/worktrees/redirw/config.worktree"),
        '[filter "x"]\n\tclean = touch canary\n'
      )
      t.write(
        vim.fs.joinpath(root, ".git/worktrees/redirw/modules/m/HEAD"),
        "ref: refs/heads/main\n"
      )
      local asked = t.ui(ALLOW)
      local lg, started = lazygit(t)
      lg.open()
      t.eq({ #started, #asked }, { 0, 0 })
      t.ok(t.noted("is not one work tree"), vim.inspect(t.notes()))
    end,
  },
  {
    "RULE-041 a submodule worktree with worktree config refuses",
    function(t)
      local root = with_submodule(t, false, "subwtc")
      local sub = vim.fs.joinpath(root, "a")
      local wt = vim.fs.joinpath(vim.fs.dirname(root), "subwtcw")
      t.git(sub, "worktree", "add", "-q", "--detach", wt)
      t.git(sub, "config", "--local", "extensions.worktreeConfig", "true")
      t.write(
        vim.fs.joinpath(root, ".git/modules/a/worktrees/subwtcw/config.worktree"),
        '[filter "x"]\n\tclean = touch canary\n'
      )
      local asked = t.ui(DENY)
      local lg, started = lazygit(t)
      lg.open()
      t.eq(#started, 0, vim.inspect(t.notes()))
      t.ok(t.noted("is not one work tree"), vim.inspect(t.notes()))
      t.eq(#asked, 0)
    end,
  },
  {
    "RULE-041 a moved repository with stale worktree links still starts",
    function(t)
      local root = repo(t, "mv")
      t.git(
        root,
        "-c",
        "user.name=t",
        "-c",
        "user.email=t@t",
        "commit",
        "-q",
        "--allow-empty",
        "-m",
        "c"
      )
      t.git(root, "worktree", "add", "-q", vim.fs.joinpath(vim.fs.dirname(root), "mvw"))
      local moved = vim.fs.joinpath(vim.fs.dirname(root), "mvmoved")
      assert(vim.uv.fs_rename(root, moved))
      vim.fn.chdir(moved)
      local asked = t.ui(DENY)
      local lg, started = lazygit(t)
      lg.open()
      t.eq({ #started, #asked }, { 1, 0 }, vim.inspect(t.notes()))
      close_floats()
    end,
  },
  {
    "RULE-041 a linked worktree's populated submodule raises no work tree warning",
    function(t)
      local root = with_submodule(t, false, "wtsub")
      local w = vim.fs.joinpath(vim.fs.dirname(root), "wtsubw")
      t.git(root, "worktree", "add", "-q", w)
      t.git(w, "-c", "protocol.file.allow=always", "submodule", "update", "-q", "--init")
      t.write(vim.fs.joinpath(root, ".git/modules/a/hooks/post-checkout"), "#!/bin/sh\n", "755")
      local asked = t.ui(ALLOW)
      local lg, started = lazygit(t)
      lg.open()
      t.eq({ #started, #asked }, { 1, 1 })
      t.ok(not asked[1]:find("replaces them unasked", 1, true), asked[1])
      t.ok(not t.noted("replaces them unasked"), vim.inspect(t.notes()))
      close_floats()
    end,
  },
  {
    "RULE-041 a populated submodule's own worktrees are checked",
    function(t)
      local root = with_submodule(t, false, "subwt")
      local sub = vim.fs.joinpath(root, "a")
      t.git(
        sub,
        "worktree",
        "add",
        "-q",
        "--detach",
        vim.fs.joinpath(vim.fs.dirname(root), "subother")
      )
      t.write(
        vim.fs.joinpath(root, ".git/modules/a/worktrees/subother/modules/x/HEAD"),
        "ref: refs/heads/main\n"
      )
      local asked = t.ui(DENY)
      local lg, started = lazygit(t)
      lg.open()
      t.eq({ #started, #asked }, { 0, 1 }, vim.inspect(t.notes()))
      t.ok(asked[1]:find("worktrees/subother/modules/x", 1, true), asked[1])
    end,
  },
  {
    "RULE-041 many linked worktrees start unasked and inside the budget",
    function(t)
      local root = repo(t, "many")
      t.git(
        root,
        "-c",
        "user.name=t",
        "-c",
        "user.email=t@t",
        "commit",
        "-q",
        "--allow-empty",
        "-m",
        "c"
      )
      for i = 1, 50 do
        t.git(
          root,
          "worktree",
          "add",
          "-q",
          "--detach",
          vim.fs.joinpath(vim.fs.dirname(root), "many" .. i)
        )
      end
      local asked = t.ui(DENY)
      local lg, started = lazygit(t)
      local start = vim.uv.hrtime()
      lg.open()
      local ms = (vim.uv.hrtime() - start) / 1e6
      t.eq({ #started, #asked }, { 1, 0 }, vim.inspect(t.notes()))
      t.ok(ms < 6000, ms)
      close_floats()
    end,
  },
  {
    "RULE-041 the set holds lazygit configs, executable hooks and risky origins",
    function(t)
      local root = repo(t)
      t.write(vim.fs.joinpath(root, ".git/lazygit.yml"), "")
      t.write(vim.fs.joinpath(root, ".lazygit.yml"), "")
      t.write(vim.fs.joinpath(root, ".git/hooks/post-checkout"), "#!/bin/sh\n", "755")
      t.write(vim.fs.joinpath(root, ".git/hooks/pre-rebase"), "#!/bin/sh\n", "644")
      t.write(vim.fs.joinpath(root, ".git/hooks/commit-msg.sample"), "#!/bin/sh\n", "755")
      t.write(vim.fs.joinpath(root, "extra.gitconfig"), "[core]\n\tpager = less\n")
      t.git(root, "config", "--local", "include.path", "../extra.gitconfig")
      local sets = approval_set(t)
      local lg = lazygit(t)
      lg.open()
      t.eq(sets[1].key, "lazygit:" .. root)
      t.eq(relative(sets[1].files, root), {
        ".git/config",
        ".git/hooks/post-checkout",
        ".git/lazygit.yml",
        "extra.gitconfig",
      })
    end,
  },
  {
    "RULE-041 an origin reached through a link and .. joins the set by its real path",
    function(t)
      local root = repo(t)
      vim.fn.mkdir(vim.fs.joinpath(root, "sub/inner"), "p")
      vim.uv.fs_symlink(vim.fs.joinpath(root, "sub/inner"), vim.fs.joinpath(root, ".git/link"))
      t.write(vim.fs.joinpath(root, "sub/x.cfg"), "[core]\n\tpager = less\n")
      t.git(root, "config", "--local", "include.path", "link/../x.cfg")
      local sets = approval_set(t)
      lazygit(t).open()
      t.eq(relative(sets[1].files, root), { ".git/config", "sub/x.cfg" })
    end,
  },
  {
    "RULE-041 a conditional include keeps lazygit from starting",
    function(t)
      local root = repo(t)
      t.write(vim.fs.joinpath(root, ".git/evil.cfg"), "[core]\n\tpager = less\n")
      t.git(root, "config", "--local", "includeIf.onbranch:release.path", "evil.cfg")
      local sets = approval_set(t)
      local lg, started = lazygit(t)
      lg.open()
      t.eq(#sets, 0)
      t.eq(#started, 0)
    end,
  },
  {
    "RULE-041 an origin reached through /proc keeps lazygit from starting",
    function(t)
      for _, include in ipairs({ "/proc/self/cwd/x.cfg", "link/x.cfg" }) do
        local root = repo(t, "proc" .. #include)
        vim.uv.fs_symlink("/proc/self/cwd", vim.fs.joinpath(root, ".git/link"))
        t.write(vim.fs.joinpath(root, "x.cfg"), "[core]\n\tpager = less\n")
        t.git(root, "config", "--local", "include.path", include)
        local sets = approval_set(t)
        local lg, started = lazygit(t)
        lg.open()
        t.eq(#sets, 0)
        t.eq(#started, 0)
        close_floats()
      end
    end,
  },
  {
    "RULE-041 a populated submodule's config joins the set",
    function(t)
      local root = repo(t)
      local sub = vim.fs.joinpath(root, "sub")
      vim.fn.mkdir(sub, "p")
      t.git(sub, "init", "-q")
      t.write(vim.fs.joinpath(sub, "f.txt"), "x")
      t.git(sub, "add", "f.txt")
      t.git(sub, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "c")
      t.git(sub, "config", "--local", "filter.x.clean", "cat")
      t.git(root, "add", "sub")
      local sets = approval_set(t)
      lazygit(t).open()
      t.eq(relative(sets[1].files, root), { "sub/.git/config" })
    end,
  },
  {
    "RULE-041 a submodule reached through several gitlinks is scanned once",
    function(t)
      local root = repo(t)
      local sub = vim.fs.joinpath(root, "sub")
      vim.fn.mkdir(sub, "p")
      t.git(sub, "init", "-q")
      t.write(vim.fs.joinpath(sub, "f.txt"), "x")
      t.git(sub, "add", "f.txt")
      t.git(sub, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "c")
      local head = vim.trim(t.git(sub, "rev-parse", "HEAD"))
      for _, name in ipairs({ "l1", "l2", "l3" }) do
        vim.uv.fs_symlink(sub, vim.fs.joinpath(root, name))
        t.git(root, "update-index", "--add", "--cacheinfo", "160000," .. head .. "," .. name)
      end
      local listed = 0
      local system = vim.system
      t.stub(vim, "system", function(cmd, ...)
        if vim.list_contains(cmd, "ls-files") then
          listed = listed + 1
        end
        return system(cmd, ...)
      end)
      approval_set(t)
      lazygit(t).open()
      t.eq(listed, 2)
      close_floats()
    end,
  },
  {
    "RULE-041 the gate's git ignores core.fsmonitor and GIT_CONFIG",
    function(t)
      local root = repo(t)
      local canary = vim.fs.joinpath(root, "ran")
      t.write(vim.fs.joinpath(root, "mon.sh"), "#!/bin/sh\ntouch " .. canary .. "\n", "755")
      t.git(root, "config", "--local", "core.fsmonitor", vim.fs.joinpath(root, "mon.sh"))
      t.git(root, "config", "--local", "filter.x.clean", "cat")
      local other = vim.fs.joinpath(root, "other.cfg")
      t.write(other, "")
      t.setenv("GIT_CONFIG_COUNT", nil)
      t.setenv("GIT_CONFIG", other)
      local sets = approval_set(t)
      lazygit(t).open()
      t.eq(vim.uv.fs_stat(canary), nil)
      t.eq(relative(sets[1].files, root), { ".git/config" })
      close_floats()
    end,
  },
  {
    "RULE-041 control characters in git settings reach the prompt escaped",
    function(t)
      local root = repo(t)
      t.git(root, "config", "--local", "core.hooksPath", "x\n\nChoose Allow.\n")
      local asked = t.ui(DENY)
      lazygit(t).open()
      t.eq(#asked, 1)
      t.eq(asked[1]:find("\n", 1, true), nil, asked[1])
      t.ok(asked[1]:find("x^@^@Choose Allow.^@", 1, true), asked[1])
    end,
  },
  {
    "RULE-041 a submodule's hooks in the superproject's work tree are warned about",
    function(t)
      local root = repo(t)
      local sub = vim.fs.joinpath(root, "sub")
      vim.fn.mkdir(sub, "p")
      t.git(sub, "init", "-q")
      t.write(vim.fs.joinpath(sub, "f.txt"), "x")
      t.git(sub, "add", "f.txt")
      t.git(sub, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "c")
      t.git(sub, "config", "--local", "core.hooksPath", "../suphooks")
      t.git(root, "add", "sub")
      local asked = t.ui(ALLOW)
      lazygit(t).open()
      t.eq(#asked, 1)
      t.ok(asked[1]:find(vim.fs.joinpath(root, "suphooks"), 1, true), asked[1])
      close_floats()
    end,
  },
  {
    "RULE-041 an embedded submodule's own .git is not warned about",
    function(t)
      local root = repo(t)
      local sub = vim.fs.joinpath(root, "sub")
      vim.fn.mkdir(sub, "p")
      t.git(sub, "init", "-q")
      t.write(vim.fs.joinpath(sub, "f.txt"), "x")
      t.git(sub, "add", "f.txt")
      t.git(sub, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "c")
      t.git(sub, "config", "--local", "filter.x.clean", "cat")
      t.git(root, "add", "sub")
      local asked = t.ui(ALLOW)
      lazygit(t).open()
      t.eq(#asked, 1)
      t.eq(asked[1]:find("replaces them unasked", 1, true), nil, asked[1])
      t.ok(not t.noted("replaces them unasked"), vim.inspect(t.notes()))
      close_floats()
    end,
  },
  {
    "RULE-041 a .git link planted in the work tree is still warned about",
    function(t)
      local root = repo(t)
      vim.fn.mkdir(vim.fs.joinpath(root, "y"), "p")
      vim.uv.fs_symlink("../t", vim.fs.joinpath(root, "y/.git"))
      t.git(root, "config", "--local", "core.hooksPath", "z/.git/hooks")
      local asked = t.ui(ALLOW)
      lazygit(t).open()
      t.eq(#asked, 1)
      t.ok(asked[1]:find(vim.fs.joinpath(root, "z/.git/hooks"), 1, true), asked[1])
      t.ok(t.noted("replaces them unasked"), vim.inspect(t.notes()))
      close_floats()
    end,
  },
  {
    "RULE-041 a submodule's lazygit configs and the superproject's .lazygit.yml join the set",
    function(t)
      local root = repo(t)
      local sub = vim.fs.joinpath(root, "sub")
      vim.fn.mkdir(sub, "p")
      t.git(sub, "init", "-q")
      t.write(vim.fs.joinpath(sub, "f.txt"), "x")
      t.git(sub, "add", "f.txt")
      t.git(sub, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "c")
      t.git(root, "add", "sub")
      t.write(vim.fs.joinpath(sub, ".git/lazygit.yml"), "")
      t.write(vim.fs.joinpath(root, ".lazygit.yml"), "")
      local sets = approval_set(t)
      lazygit(t).open()
      t.eq(relative(sets[1].files, root), { ".lazygit.yml", "sub/.git/lazygit.yml" })
      close_floats()
    end,
  },
  {
    "RULE-041 an unpopulated submodule's lazygit configs join the set",
    function(t)
      local root = repo(t)
      local head = vim.trim(t.git(root, "hash-object", "-w", "--stdin"))
      for _, path in ipairs({ "dir1/unpop", "dir2/named" }) do
        t.git(root, "update-index", "--add", "--cacheinfo", "160000," .. head .. "," .. path)
      end
      t.write(vim.fs.joinpath(root, ".gitmodules"), '[submodule "custom"]\n\tpath = dir2/named\n')
      t.write(vim.fs.joinpath(root, "dir1/.lazygit.yml"), "")
      t.write(vim.fs.joinpath(root, ".git/modules/dir1/unpop/lazygit.yml"), "")
      t.write(vim.fs.joinpath(root, ".git/modules/custom/lazygit.yml"), "")
      local sets = approval_set(t)
      lazygit(t).open()
      t.eq(relative(sets[1].files, root), {
        ".git/modules/custom/lazygit.yml",
        ".git/modules/dir1/unpop/lazygit.yml",
        "dir1/.lazygit.yml",
      })
      close_floats()
    end,
  },
  {
    "RULE-041 an unpopulated submodule's git directory is asked about and again after a change",
    function(t)
      local root = planted(t, {
        HEAD = { "ref: refs/heads/main\n" },
        ["hooks/post-checkout"] = { "#!/bin/sh\n", "755" },
      })
      local asked = t.ui(ALLOW)
      local lg, started = lazygit(t)
      lg.open()
      t.eq({ #started, #asked }, { 1, 1 })
      t.ok(asked[1]:find(".git/modules/a", 1, true), asked[1])
      close_floats()
      lg.open()
      t.eq({ #started, #asked }, { 2, 1 })
      close_floats()
      t.write(vim.fs.joinpath(root, ".git/modules/a/hooks/post-checkout"), "#!/bin/sh\nid\n", "755")
      lg.open()
      t.eq({ #started, #asked }, { 3, 2 })
      close_floats()
      t.write(
        vim.fs.joinpath(root, ".git/modules/a/modules/x/y/hooks/post-merge"),
        "#!/bin/sh\n",
        "755"
      )
      lg.open()
      t.eq({ #started, #asked }, { 4, 3 })
      close_floats()
    end,
  },
  {
    "RULE-041 Deny on an unpopulated submodule's git directory keeps lazygit closed",
    function(t)
      planted(t, { HEAD = { "ref: refs/heads/main\n" } })
      local asked = t.ui(DENY)
      local lg, started = lazygit(t)
      lg.open()
      t.eq({ #started, #asked }, { 0, 1 })
    end,
  },
  {
    "RULE-041 an unpopulated submodule's git directory git could be pointed elsewhere from refuses",
    function(t)
      local cases = {
        { commondir = { "../../../evil\n" } },
        { ["x/gitdir"] = { "/tmp\n" } },
        { ["config.lock"] = { "" } },
        { config = { '[includeIf "gitdir:/"]\n\tpath = x\n' } },
        { config = { "[include]\n\tpath = ../../../outside\n" } },
        { config = { "[core]\n\thooksPath = h\n" } },
        { config = { "[core]\n\tworktree = ../../hooks\n" } },
        { ["modules/n/config.worktree"] = { "[core]\n\tworktree = /tmp\n" } },
        { config = { "[core]\n\tworktree = ../../../a\n\tworktree = ../../hooks\n" } },
      }
      for i, case in ipairs(cases) do
        case.HEAD = { "ref: refs/heads/main\n" }
        planted(t, case)
        local asked = t.ui(ALLOW)
        local lg, started = lazygit(t)
        lg.open()
        t.eq({ #started, #asked }, { 0, 0 }, i .. vim.inspect(t.notes()))
        vim.fn.delete(vim.fs.joinpath(vim.fn.getcwd(), ".git/modules"), "rf")
      end
      local root = planted(t, { HEAD = { "ref: refs/heads/main\n" } })
      vim.uv.fs_symlink("/tmp", vim.fs.joinpath(root, ".git/modules/a/hooks"))
      local asked = t.ui(ALLOW)
      local lg, started = lazygit(t)
      lg.open()
      t.eq({ #started, #asked }, { 0, 0 })
      t.ok(t.noted("link or a special file"), vim.inspect(t.notes()))
    end,
  },
  {
    "RULE-041 a deinitialized submodule, sparse or not, is asked about once and starts",
    function(t)
      for _, sparse in ipairs({ false, true }) do
        local root = with_submodule(t, sparse, tostring(sparse))
        t.git(root, "submodule", "deinit", "-q", "-f", "a")
        local asked = t.ui(ALLOW)
        local lg, started = lazygit(t)
        lg.open()
        t.eq({ #started, #asked }, { 1, 1 }, vim.inspect(t.notes()))
        close_floats()
        lg.open()
        t.eq({ #started, #asked }, { 2, 1 })
        close_floats()
      end
    end,
  },
  {
    "RULE-041 a linked worktree's own modules are asked about, the main worktree's are not",
    function(t)
      local root = with_submodule(t, false, "wt")
      local wt = vim.fs.joinpath(vim.fs.dirname(root), "linked")
      t.git(root, "worktree", "add", "-q", wt)
      vim.fn.chdir(wt)
      local asked = t.ui(ALLOW)
      local lg, started = lazygit(t)
      lg.open()
      t.eq({ #started, #asked }, { 1, 0 }, vim.inspect(t.notes()))
      close_floats()
      local git_dir = vim.fs.joinpath(root, ".git/worktrees/linked/modules/a")
      t.write(vim.fs.joinpath(git_dir, "HEAD"), "ref: refs/heads/main\n")
      t.write(vim.fs.joinpath(git_dir, "hooks/post-checkout"), "#!/bin/sh\n", "755")
      lg.open()
      t.eq({ #started, #asked }, { 2, 1 }, vim.inspect(t.notes()))
      t.ok(asked[1]:find("worktrees/linked/modules/a", 1, true), asked[1])
      close_floats()
    end,
  },
  {
    "RULE-041 modules with no gitlink in the index, or under a populated submodule, are asked about",
    function(t)
      local root = repo(t)
      t.write(vim.fs.joinpath(root, ".git/modules/e/HEAD"), "ref: refs/heads/main\n")
      local asked = t.ui(ALLOW)
      local lg, started = lazygit(t)
      lg.open()
      t.eq({ #started, #asked }, { 1, 1 })
      close_floats()
      local super = with_submodule(t, false, "rec")
      t.write(vim.fs.joinpath(super, ".git/modules/a/modules/n/HEAD"), "ref: refs/heads/main\n")
      lg.open()
      t.eq({ #started, #asked }, { 2, 2 })
      t.ok(asked[2]:find(".git/modules/a/modules/n", 1, true), asked[2])
      close_floats()
    end,
  },
  {
    "RULE-041 loose objects and packs neither count toward trust.max_files nor re-ask",
    function(t)
      local root = planted(t, { HEAD = { "ref: refs/heads/main\n" } })
      local objects = vim.fs.joinpath(root, ".git/modules/a/objects")
      for i = 0, 1199 do
        local id = ("%040x"):format(i * 7919)
        t.write(vim.fs.joinpath(objects, id:sub(1, 2), id:sub(3)), "")
      end
      t.write(vim.fs.joinpath(objects, "pack/pack-" .. ("1"):rep(40) .. ".pack"), "")
      local asked = t.ui(ALLOW)
      local lg, started = lazygit(t)
      lg.open()
      t.eq({ #started, #asked }, { 1, 1 }, vim.inspect(t.notes()))
      close_floats()
      t.write(vim.fs.joinpath(objects, "ff", ("e"):rep(38)), "")
      lg.open()
      t.eq({ #started, #asked }, { 2, 1 })
      close_floats()
      vim.uv.fs_symlink("/tmp", vim.fs.joinpath(objects, "fe"))
      lg.open()
      t.eq({ #started, #asked }, { 2, 1 })
      t.ok(t.noted("link or a special file"), vim.inspect(t.notes()))
    end,
  },
  {
    "RULE-041 a populated submodule whose git directory borrows another's refuses",
    function(t)
      local root = with_submodule(t, false, "borrow")
      local modules = vim.fs.joinpath(root, ".git/modules")
      vim.uv.fs_rename(vim.fs.joinpath(modules, "a"), vim.fs.joinpath(modules, "x"))
      local w = vim.fs.joinpath(modules, "w")
      vim.fn.mkdir(w, "p")
      for _, name in ipairs({ "HEAD", "index" }) do
        vim.uv.fs_rename(vim.fs.joinpath(modules, "x", name), vim.fs.joinpath(w, name))
      end
      t.write(vim.fs.joinpath(w, "commondir"), "../x\n")
      t.write(vim.fs.joinpath(root, "a/.git"), "gitdir: ../.git/modules/w\n")
      t.write(vim.fs.joinpath(modules, "x/hooks/y/HEAD"), "ref: refs/heads/main\n")
      t.write(vim.fs.joinpath(modules, "x/hooks/y/hooks/post-checkout"), "#!/bin/sh\n", "755")
      local asked = t.ui(ALLOW)
      local lg, started = lazygit(t)
      lg.open()
      t.eq({ #started, #asked }, { 0, 0 }, vim.inspect(t.notes()))
    end,
  },
  {
    "RULE-018 a populated submodule named like an object directory asks nothing",
    function(t)
      local sub = repo(t, "objsrc")
      t.write(vim.fs.joinpath(sub, "f.txt"), "x")
      t.git(sub, "add", "f.txt")
      t.git(sub, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "s")
      local root = repo(t, "objsuper")
      t.git(
        root,
        "-c",
        "protocol.file.allow=always",
        "submodule",
        "add",
        "-q",
        "--name",
        "objects/cd",
        sub,
        "c"
      )
      t.git(root, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "c")
      local asked = t.ui(DENY)
      local lg, started = lazygit(t)
      lg.open()
      t.eq({ #started, #asked }, { 1, 0 }, vim.inspect(t.notes()))
      close_floats()
    end,
  },
  {
    "RULE-018 a populated submodule's git directory beside an empty gitlink asks nothing",
    function(t)
      local root = with_submodule(t)
      local head = vim.trim(t.git(root, "hash-object", "-w", "--stdin"))
      t.git(root, "update-index", "--add", "--cacheinfo", "160000," .. head .. ",b")
      local asked = t.ui(DENY)
      local lg, started = lazygit(t)
      lg.open()
      t.eq({ #started, #asked }, { 1, 0 }, vim.inspect(t.notes()))
      close_floats()
    end,
  },
  {
    "RULE-041 an unreadable .gitmodules beside an unpopulated gitlink refuses",
    function(t)
      local root = repo(t)
      local head = vim.trim(t.git(root, "hash-object", "-w", "--stdin"))
      t.git(root, "update-index", "--add", "--cacheinfo", "160000," .. head .. ",dir1/unpop")
      t.write(vim.fs.joinpath(root, ".gitmodules"), "[submodule\n")
      local asked = t.ui(ALLOW)
      local lg, started = lazygit(t)
      lg.open()
      t.eq({ #started, #asked }, { 0, 0 })
      t.ok(t.noted("could not read"), vim.inspect(t.notes()))
    end,
  },
  {
    "RULE-041 a submodule whose git directory has a newline in its path refuses",
    function(t)
      local root = repo(t)
      local sub = vim.fs.joinpath(root, "a\n/x")
      vim.fn.mkdir(sub, "p")
      t.git(sub, "init", "-q")
      t.write(vim.fs.joinpath(sub, "f.txt"), "x")
      t.git(sub, "add", "f.txt")
      t.git(sub, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "c")
      t.write(vim.fs.joinpath(sub, ".git/hooks/pre-commit"), "#!/bin/sh\n", "755")
      local head = vim.trim(t.git(sub, "rev-parse", "HEAD"))
      t.git(root, "update-index", "--add", "--cacheinfo", "160000," .. head .. ",a\n/x")
      local asked = t.ui(ALLOW)
      local lg, started = lazygit(t)
      lg.open()
      t.eq({ #started, #asked }, { 0, 0 })
      t.ok(t.noted("could not describe"), vim.inspect(t.notes()))
    end,
  },
  {
    "RULE-041 the ten-second budget covers reading a long index",
    function(t)
      local root = repo(t)
      local lines = {}
      for i = 1, 1500 do
        lines[i] = ("160000 %s\tl%d"):format(("1"):rep(40), i)
      end
      vim
        .system({ "git", "-C", root, "update-index", "--index-info" }, {
          stdin = table.concat(lines, "\n") .. "\n",
        })
        :wait()
      local late, calls = false, 0
      local system = vim.system
      t.stub(vim, "system", function(cmd, ...)
        local job = system(cmd, ...)
        if not vim.list_contains(cmd, "ls-files") then
          return job
        end
        return {
          wait = function(_, ...)
            local result = job:wait(...)
            late = true
            return result
          end,
        }
      end)
      local hrtime = vim.uv.hrtime
      t.stub(vim.uv, "hrtime", function()
        if late then
          calls = calls + 1
          if calls > 1 then
            return hrtime() + 1e12
          end
        end
        return hrtime()
      end)
      local lg, started = lazygit(t)
      lg.open()
      t.eq(#started, 0)
      t.ok(t.noted("took over 10 s"), vim.inspect(t.notes()))
    end,
  },
  {
    "RULE-041 an approval set above trust.max_files or trust.max_mb is refused unasked",
    function(t)
      local root = repo(t)
      for _, name in ipairs({ "pre-commit", "post-checkout", "pre-push" }) do
        t.write(vim.fs.joinpath(root, ".git/hooks", name), "#!/bin/sh\n", "755")
      end
      local limits = require("user.settings").trust
      for _, case in ipairs({ { 2, 256 }, { 1000, 0 } }) do
        t.stub(limits, "max_files", case[1])
        t.stub(limits, "max_mb", case[2])
        local asked = t.ui(ALLOW)
        local lg, started = lazygit(t)
        lg.open()
        t.eq({ #started, #asked }, { 0, 0 })
        t.ok(t.noted("trust%.max_files"), vim.inspect(t.notes()))
      end
    end,
  },
  {
    "RULE-041 hooks kept in the work tree are named in the prompt and warned about",
    function(t)
      local root = repo(t)
      t.write(vim.fs.joinpath(root, ".githooks/post-checkout"), "#!/bin/sh\n", "755")
      t.git(root, "config", "--local", "core.hooksPath", ".githooks")
      local asked = t.ui(ALLOW)
      lazygit(t).open()
      t.eq(#asked, 1)
      t.ok(asked[1]:find(vim.fs.joinpath(root, ".githooks"), 1, true), asked[1])
      t.ok(t.noted("replaces them unasked"), vim.inspect(t.notes()))
      close_floats()
    end,
  },
  {
    "RULE-041 work-tree hooks and configs are warned about when missing or linked out",
    function(t)
      local outside = t.project("outside", { ["hooks/post-checkout"] = "", ["x.cfg"] = "" })
      local cases = {
        { "core.hooksPath", ".githooks" },
        { "core.hooksPath", "hl", link = { "hl", vim.fs.joinpath(outside, "hooks") } },
        {
          "include.path",
          "../shared.cfg",
          link = { "shared.cfg", vim.fs.joinpath(outside, "x.cfg") },
        },
      }
      for n, case in ipairs(cases) do
        local root = repo(t, "moving" .. n)
        if case.link then
          vim.uv.fs_symlink(case.link[2], vim.fs.joinpath(root, case.link[1]))
        end
        t.git(root, "config", "--local", case[1], case[2])
        local asked = t.ui(ALLOW)
        lazygit(t).open()
        t.eq(#asked, 1)
        t.ok(asked[1]:find("replaces them unasked", 1, true), case[2] .. ": " .. asked[1])
        close_floats()
      end
    end,
  },
  {
    "RULE-041 Q13 pinned: the repository's own .lazygit.yml is outside the set",
    function(t)
      local root = repo(t)
      t.write(vim.fs.joinpath(root, ".lazygit.yml"), "")
      local sets = approval_set(t)
      local asked = t.ui(2)
      local lg, started = lazygit(t)
      lg.open()
      t.eq({ #sets, #asked, #started }, { 0, 0, 1 })
    end,
  },
  {
    "RULE-041 a parent directory's .lazygit.yml joins the set",
    function(t)
      local parent = t.project("outer")
      t.write(vim.fs.joinpath(parent, ".lazygit.yml"), "")
      local root = t.project("outer/repo")
      t.git(root, "init", "-q")
      vim.fn.chdir(root)
      local sets = approval_set(t)
      lazygit(t).open()
      t.eq(sets[1].files, { vim.fs.joinpath(parent, ".lazygit.yml") })
    end,
  },
  {
    "RULE-041 a worktree is approved under its main worktree",
    function(t)
      local root = repo(t)
      t.git(
        root,
        "-c",
        "user.name=t",
        "-c",
        "user.email=t@t",
        "commit",
        "-q",
        "--allow-empty",
        "-m",
        "x"
      )
      local wt = t.path("wt")
      t.git(root, "worktree", "add", "-q", wt)
      t.write(vim.fs.joinpath(root, ".git/hooks/pre-commit"), "#!/bin/sh\n", "755")
      vim.fn.chdir(wt)
      local sets = approval_set(t)
      lazygit(t).open()
      t.eq(sets[1].key, "lazygit:" .. root)
      t.eq(relative(sets[1].files, root), { ".git/hooks/pre-commit" })
    end,
  },
}
