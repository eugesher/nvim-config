local function map(mode, lhs, rhs, desc)
  vim.keymap.set(mode, lhs, rhs, { desc = desc, silent = true })
end

local function map_keep_clipboard(mode, lhs, desc)
  vim.keymap.set(mode, lhs, function()
    if vim.v.register:find('^[%+%*"]$') then
      return '"_' .. lhs
    end
    return lhs
  end, { desc = desc, expr = true, silent = true })
end

local function write_all()
  local written = 0
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if
      vim.bo[buf].modified
      and vim.bo[buf].buftype == ""
      and vim.api.nvim_buf_get_name(buf) ~= ""
    then
      local ok, err = pcall(vim.api.nvim_buf_call, buf, function()
        vim.cmd("silent write")
      end)
      if not ok then
        vim.notify(err, vim.log.levels.ERROR)
      elseif not vim.bo[buf].modified then
        written = written + 1
      end
    end
  end
  vim.notify(("%d buffer%s written"):format(written, written == 1 and "" or "s"))
end

local function yank_path(modifier)
  return function()
    local path = vim.fn.expand("%" .. modifier)
    if not require("core.text").printable(path) then
      vim.notify("Path holds a control or invisible character, not copied", vim.log.levels.WARN)
      return
    end
    vim.fn.setreg("+", path)
  end
end

local function yank_path_lines(modifier)
  return function()
    local first, last = vim.fn.line("v"), vim.fn.line(".")
    if first > last then
      first, last = last, first
    end
    vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "n", false)
    local path = vim.fn.expand("%" .. modifier)
    if not require("core.text").printable(path) then
      vim.notify("Path holds a control or invisible character, not copied", vim.log.levels.WARN)
      return
    end
    local range = first == last and tostring(first) or first .. "-" .. last
    vim.fn.setreg("+", path .. ":" .. range)
  end
end

map("n", "<leader>w", write_all, "Write all buffers")
map("n", "<leader>Q", "<cmd>qa<CR>", "Quit all")
map("n", "<leader>A", "<cmd>restart!<CR>", "Restart Neovim")
map("n", "<leader>by", yank_path(":."), "Yank buffer path")
map("x", "<leader>by", yank_path_lines(":."), "Yank buffer path:lines")
map("n", "<leader>bY", yank_path(":p:~"), "Yank buffer full path")
map("x", "<leader>bY", yank_path_lines(":p:~"), "Yank buffer full path:lines")
map("n", "<leader>gg", function()
  require("core.lazygit").open()
end, "Lazygit")
map("n", "<leader>gl", function()
  require("core.lazygit").open({ "log" })
end, "Log (lazygit)")

map("n", "<Esc>", "<cmd>nohlsearch<CR>", "Clear search highlight")
map("n", "n", "nzzzv", "Next match (centered)")
map("n", "N", "Nzzzv", "Previous match (centered)")

map("n", "<C-h>", "<C-w>h", "Go to left window")
map("n", "<C-j>", "<C-w>j", "Go to lower window")
map("n", "<C-k>", "<C-w>k", "Go to upper window")
map("n", "<C-l>", "<C-w>l", "Go to right window")
map("n", "<C-Up>", "<cmd>resize +2<CR>", "Increase window height")
map("n", "<C-Down>", "<cmd>resize -2<CR>", "Decrease window height")
map("n", "<C-Left>", "<cmd>vertical resize -2<CR>", "Decrease window width")
map("n", "<C-Right>", "<cmd>vertical resize +2<CR>", "Increase window width")

map("n", "<C-d>", "<C-d>zz", "Half page down (centered)")
map("n", "<C-u>", "<C-u>zz", "Half page up (centered)")

map("x", "<", "<gv", "Indent left, keep selection")
map("x", ">", ">gv", "Indent right, keep selection")
map("x", "p", "P", "Paste without overwriting the register")
map_keep_clipboard("n", "d", "Delete (keeps clipboard)")
map_keep_clipboard("n", "D", "Delete to end of line (keeps clipboard)")
map_keep_clipboard("n", "c", "Change (keeps clipboard)")
map_keep_clipboard("n", "C", "Change to end of line (keeps clipboard)")
map_keep_clipboard("n", "s", "Substitute character (keeps clipboard)")
map_keep_clipboard("n", "S", "Substitute line (keeps clipboard)")
map_keep_clipboard("n", "x", "Delete character (keeps clipboard)")
map_keep_clipboard("n", "X", "Delete character before cursor (keeps clipboard)")
map("n", "<A-j>", "<cmd>silent! execute 'move .+' . v:count1<CR>==", "Move line down")
map("n", "<A-k>", "<cmd>silent! execute 'move .-' . (v:count1 + 1)<CR>==", "Move line up")
map(
  "x",
  "<A-j>",
  [[:<C-u>silent! execute "'<,'>move '>+" . v:count1<CR>gv=gv]],
  "Move selection down"
)
map(
  "x",
  "<A-k>",
  [[:<C-u>silent! execute "'<,'>move '<-" . (v:count1 + 1)<CR>gv=gv]],
  "Move selection up"
)
map("n", "J", function()
  local view = vim.fn.winsaveview()
  vim.cmd("normal! " .. vim.v.count1 .. "J")
  vim.fn.winrestview(view)
end, "Join lines (keep cursor)")

map("n", "]e", function()
  vim.diagnostic.jump({ count = vim.v.count1, severity = vim.diagnostic.severity.ERROR })
end, "Next error")
map("n", "[e", function()
  vim.diagnostic.jump({ count = -vim.v.count1, severity = vim.diagnostic.severity.ERROR })
end, "Previous error")
