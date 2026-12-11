return {
  {
    "a Deny names the :ProjectTrust forget command that undoes it",
    function(t)
      local root = t.project("denied", { ["package.json"] = "{}" })
      local trust = require("core.trust")
      local ok = t.with_ui(2, function()
        return trust.allowed(root)
      end)
      t.eq(ok, false)
      local command
      for _, note in ipairs(t.notes()) do
        command = command or tostring(note):match("(:ProjectTrust forget [^\n]+)")
      end
      t.eq(command, ":ProjectTrust forget " .. root)
      vim.cmd(command:sub(2))
      t.eq(t.store()[root], nil, "forgotten")
      local again, asked = t.with_ui(1, function()
        return trust.allowed(root)
      end)
      t.eq({ again, #asked }, { true, 1 }, "the next use asks again")
    end,
  },
  {
    "a denied approval set names its own key in the forget command",
    function(t)
      local file = t.write(t.path("approval-set/hook"), "a")
      local trust = require("core.trust")
      t.with_ui(2, function()
        return trust.approve("lazygit:/repo", { file }, "Repository", "runs")
      end)
      t.ok(t.noted(":ProjectTrust forget lazygit:/repo"), vim.inspect(t.notes()))
      vim.cmd("ProjectTrust forget lazygit:/repo")
      local ok, asked = t.with_ui(1, function()
        return trust.approve("lazygit:/repo", { file }, "Repository", "runs")
      end)
      t.eq({ ok, #asked }, { true, 1 })
    end,
  },
  {
    "Allow and Ignore print no forget hint",
    function(t)
      local trust = require("core.trust")
      for _, choice in ipairs({ 1, 3 }) do
        local root = t.project("quiet" .. choice, { ["package.json"] = "{}" })
        t.with_ui(choice, function()
          return trust.allowed(root)
        end)
      end
      t.ok(not t.noted(":ProjectTrust forget"), vim.inspect(t.notes()))
    end,
  },
  {
    "a name the command cannot take back gets no forget command",
    function(t)
      local trust = require("core.trust")
      for _, name in ipairs({ "app ", "two  spaces", "back\\slash" }) do
        local root = t.project("odd-names/" .. name, { ["package.json"] = "{}" })
        t.with_ui(2, function()
          return trust.allowed(root)
        end)
      end
      t.ok(not t.noted(":ProjectTrust forget"), vim.inspect(t.notes()))
      t.ok(t.noted("undo with :ProjectTrust list, then forget"), vim.inspect(t.notes()))
    end,
  },
}
