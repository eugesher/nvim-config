local repo = vim.fs.dirname(vim.fs.dirname(vim.fs.normalize(vim.fn.fnamemodify(arg[0], ":p"))))
local sandbox = vim.env.TEST_SANDBOX

local function abort(message)
  io.stderr:write(message .. "\n")
  os.exit(2)
end

if not sandbox or sandbox == "" then
  abort("TEST_SANDBOX is not set: run tests/run.sh")
end
for _, kind in ipairs({ "config", "data", "state", "cache" }) do
  local dir = vim.fn.stdpath(kind)
  if not vim.fs.relpath(sandbox, dir) then
    abort(("stdpath(%q) is %s, outside the sandbox"):format(kind, dir))
  end
end

local home = vim.fs.joinpath(sandbox, "home")
vim.env.TEST_REPO = repo
vim.uv.os_homedir = function()
  return home
end

for _, key in ipairs({ "path", "cpath" }) do
  package[key] = table.concat(
    vim.tbl_filter(function(entry)
      return entry:sub(1, 1) == "/"
    end, vim.split(package[key], ";", { plain = true })),
    ";"
  )
end

package.path = table.concat({
  repo .. "/nvim/lua/?.lua",
  repo .. "/nvim/lua/?/init.lua",
  repo .. "/tests/?.lua",
  package.path,
}, ";")

local out_path, junit_path
local patterns = {}
local i = 1
while i <= #arg do
  if arg[i] == "--out" then
    out_path = arg[i + 1]
    i = i + 2
  elseif arg[i] == "--junit" then
    junit_path = arg[i + 1]
    i = i + 2
  else
    patterns[#patterns + 1] = arg[i]
    i = i + 1
  end
end

local function selected(name)
  if #patterns == 0 then
    return true
  end
  return vim.iter(patterns):any(function(pattern)
    return name:find(pattern, 1, true) ~= nil
  end)
end

local specs = {}
for name, kind in vim.fs.dir(repo .. "/tests") do
  if kind == "file" and name:match("_spec%.lua$") then
    specs[#specs + 1] = name
  end
end
table.sort(specs)

local helpers = require("helpers")
local results = {}
local counter = 0

for _, spec in ipairs(specs) do
  local cases = dofile(vim.fs.joinpath(repo, "tests", spec))
  for _, case in ipairs(cases) do
    local name, fn = case[1], case[2]
    if selected(name) then
      counter = counter + 1
      local work = vim.fs.joinpath(home, "work", tostring(counter))
      vim.fn.mkdir(work, "p")
      helpers.reset(work)
      local started = vim.uv.hrtime()
      local ok, err = xpcall(fn, debug.traceback, helpers)
      helpers.restore()
      results[#results + 1] = {
        spec = spec:gsub("%.lua$", ""),
        name = name,
        ok = ok,
        err = ok and "" or tostring(err),
        seconds = (vim.uv.hrtime() - started) / 1e9,
      }
      io.write(("%s %s\n"):format(ok and "PASS" or "FAIL", name))
      if not ok then
        io.write("  " .. tostring(err):gsub("\n", "\n  ") .. "\n")
      end
    end
  end
end

local failed = #vim.tbl_filter(function(result)
  return not result.ok
end, results)
io.write(
  ("tests executed: %d, passed: %d, failed: %d\n"):format(#results, #results - failed, failed)
)

if out_path then
  local lines = {}
  for _, result in ipairs(results) do
    local message = result.err:match("^[^\n]*") or ""
    lines[#lines + 1] = table.concat({ result.ok and "PASS" or "FAIL", result.name, message }, "\t")
  end
  local file = assert(io.open(out_path, "w"))
  file:write(table.concat(lines, "\n") .. "\n")
  file:close()
end

local function utf8_only(text)
  local out, i = {}, 1
  while i <= #text do
    local byte = text:byte(i)
    local size = byte < 0x80 and 1
      or (byte >= 0xC2 and byte <= 0xDF) and 2
      or (byte >= 0xE0 and byte <= 0xEF) and 3
      or (byte >= 0xF0 and byte <= 0xF4) and 4
      or 0
    local seq = size > 0 and text:sub(i, i + size - 1) or ""
    if size > 0 and #seq == size and not seq:sub(2):find("[^\128-\191]") then
      out[#out + 1] = seq
      i = i + size
    else
      out[#out + 1] = "?"
      i = i + 1
    end
  end
  return table.concat(out)
end

local function xml(text)
  text = utf8_only(text):gsub("[%z\1-\8\11\12\14-\31]", "")
  return (text:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub('"', "&quot;"))
end

if junit_path then
  local lines = {
    '<?xml version="1.0" encoding="UTF-8"?>',
    ('<testsuites tests="%d" failures="%d">'):format(#results, failed),
  }
  local suites, order = {}, {}
  for _, result in ipairs(results) do
    if not suites[result.spec] then
      suites[result.spec] = {}
      order[#order + 1] = result.spec
    end
    table.insert(suites[result.spec], result)
  end
  for _, spec in ipairs(order) do
    local cases = suites[spec]
    local spec_failed = #vim.tbl_filter(function(result)
      return not result.ok
    end, cases)
    lines[#lines + 1] = ('  <testsuite name="%s" tests="%d" failures="%d" errors="0" skipped="0">'):format(
      xml(spec),
      #cases,
      spec_failed
    )
    for _, result in ipairs(cases) do
      local open = ('    <testcase classname="%s" name="%s" time="%.3f"'):format(
        xml(result.spec),
        xml(result.name),
        result.seconds
      )
      if result.ok then
        lines[#lines + 1] = open .. "/>"
      else
        lines[#lines + 1] = open .. ">"
        lines[#lines + 1] = ('      <failure message="%s">%s</failure>'):format(
          xml(result.err:match("^[^\n]*") or ""),
          xml(result.err)
        )
        lines[#lines + 1] = "    </testcase>"
      end
    end
    lines[#lines + 1] = "  </testsuite>"
  end
  lines[#lines + 1] = "</testsuites>"
  local file = assert(io.open(junit_path, "w"))
  file:write(table.concat(lines, "\n") .. "\n")
  file:close()
end

os.exit((failed > 0 or #results == 0) and 1 or 0)
