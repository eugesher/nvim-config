local M = {}

local INVISIBLE = {
  "\194\173",
  "\205\143",
  "\216\156",
  "\225\133[\159\160]",
  "\225\158[\180\181]",
  "\225\160[\139-\143]",
  "\226\128[\168\169]",
  "\226\160\128",
  "\227\133\164",
  "\239\190\160",
  "\240\147\144[\176-\191]",
  "\240\155\178[\160-\163]",
  "\240\157\133[\179-\186]",
  "\243\160[\128-\191]",
  "\226\128[\140\141]\226\128[\140\141]",
  "\226\128[\140\141]\239\184[\128-\143]",
  "\239\184[\128-\143]\239\184[\128-\143]",
  "^\239\184[\128-\143]",
  "[%z\1-\127]\239\184[\128-\143]",
}

local SPACES = {
  "\194\160",
  "\225\154\128",
  "\226\128[\128-\138\175]",
  "\226\129\159",
  "\227\128\128",
}

local function holds(text, patterns)
  for _, pattern in ipairs(patterns) do
    if text:find(pattern) then
      return true
    end
  end
  return false
end

function M.printable(text)
  if text:find("%c") or vim.fn.strtrans(text) ~= text then
    return false
  end
  return not holds(text, INVISIBLE)
end

function M.word(text)
  return M.printable(text) and not holds(text, SPACES)
end

return M
