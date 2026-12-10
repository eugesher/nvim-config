local user = require("user.settings")

local function augroup(name)
  return vim.api.nvim_create_augroup("core_" .. name, { clear = true })
end
local autocmd = vim.api.nvim_create_autocmd

autocmd("TextYankPost", {
  group = augroup("highlight_yank"),
  desc = "Briefly highlight yanked text",
  callback = function()
    vim.hl.on_yank()
  end,
})

local function holds_secrets(name)
  local tails = { vim.fs.basename(name), vim.fs.basename(vim.fn.resolve(name)) }
  return vim.iter(user.editor.no_undo_files):any(function(pattern)
    local regex = vim.regex("\\c" .. vim.fn.glob2regpat(pattern))
    return vim.iter(tails):any(function(tail)
      return regex:match_str(tail) ~= nil
    end)
  end)
end

local touched_secrets = false

autocmd({ "BufReadPre", "BufNewFile", "BufFilePost", "BufWritePre" }, {
  group = augroup("no_undo_files"),
  desc = "Keep no undo history on disk for files that hold secrets",
  callback = function(event)
    local name = event.event == "BufWritePre" and event.match
      or vim.api.nvim_buf_get_name(event.buf)
    if holds_secrets(name) then
      touched_secrets = true
      vim.b[event.buf].no_undo_file = true
      vim.bo[event.buf].undofile = false
    elseif
      vim.b[event.buf].no_undo_file
      and (event.event ~= "BufWritePre" or name == vim.api.nvim_buf_get_name(event.buf))
    then
      vim.b[event.buf].no_undo_file = nil
      vim.bo[event.buf].undofile = vim.go.undofile
    end
  end,
})

autocmd("FileReadPre", {
  group = augroup("no_undo_read"),
  desc = "Note a file that holds secrets read into another buffer",
  callback = function(event)
    if holds_secrets(event.match) then
      touched_secrets = true
    end
  end,
})

autocmd("VimLeavePre", {
  group = augroup("no_undo_shada"),
  desc = "Write no registers or histories after a file that holds secrets",
  callback = function()
    if not touched_secrets or vim.o.shada == "" then
      return
    end
    local items = vim.tbl_filter(function(item)
      return not item:find('^[<":/@!]')
    end, vim.split(vim.o.shada, ",", { plain = true }))
    vim.o.shada = table.concat(vim.list_extend(items, { "<0", ":0", "/0", "@0" }), ",")
    for _, kind in ipairs({ ":", "/", "@", "=" }) do
      vim.fn.histdel(kind)
    end
  end,
})

autocmd("BufWritePre", {
  group = augroup("trim_whitespace"),
  desc = "Trim trailing whitespace (markdown excluded: two spaces = line break)",
  callback = function(event)
    local bo = vim.bo[event.buf]
    if bo.filetype == "markdown" or bo.binary or not bo.modifiable then
      return
    end
    local view = vim.fn.winsaveview()
    vim.cmd([[keeppatterns silent! %s/\s\+$//e]])
    vim.fn.winrestview(view)
  end,
})

autocmd("BufReadPre", {
  group = augroup("restore_cursor"),
  desc = "Restore the last cursor position",
  callback = function(event)
    autocmd("FileType", {
      buffer = event.buf,
      once = true,
      callback = function()
        local ft = vim.bo[event.buf].filetype
        if ft:find("commit") or ft == "gitrebase" or ft == "xxd" or vim.wo.diff then
          return
        end
        local mark = vim.api.nvim_buf_get_mark(event.buf, '"')
        if mark[1] >= 1 and mark[1] <= vim.api.nvim_buf_line_count(event.buf) then
          pcall(vim.api.nvim_win_set_cursor, 0, mark)
        end
      end,
    })
  end,
})

if #user.editor.readonly_dirs > 0 then
  autocmd("BufReadPost", {
    group = augroup("readonly_dirs"),
    pattern = vim.tbl_map(function(dir)
      return "*/" .. dir .. "/*"
    end, user.editor.readonly_dirs),
    desc = "Open files from dependency directories read-only",
    callback = function(event)
      vim.bo[event.buf].readonly = true
      vim.bo[event.buf].modifiable = false
    end,
  })
end

autocmd("VimResized", {
  group = augroup("equalize_splits"),
  desc = "Equalize splits after the terminal is resized",
  callback = function()
    local tab = vim.api.nvim_get_current_tabpage()
    vim.cmd("tabdo wincmd =")
    vim.api.nvim_set_current_tabpage(tab)
  end,
})

autocmd("FileType", {
  group = augroup("close_with_q"),
  pattern = { "help", "qf", "man", "checkhealth", "lspinfo", "dbout" },
  desc = "Close auxiliary buffers with q",
  callback = function(event)
    vim.bo[event.buf].buflisted = false
    vim.keymap.set("n", "q", function()
      if not pcall(vim.cmd.close) then
        vim.api.nvim_buf_delete(event.buf, { force = true })
      end
    end, { buffer = event.buf, silent = true, desc = "Close window" })
  end,
})

autocmd("FileType", {
  group = augroup("formatoptions"),
  desc = "Do not continue comments on new lines",
  callback = function()
    vim.opt_local.formatoptions:remove({ "c", "r", "o" })
  end,
})

autocmd("BufWritePre", {
  group = augroup("auto_mkdir"),
  desc = "Create missing parent directories on write",
  callback = function(event)
    if event.match:match("^%w%w+:[\\/][\\/]") then
      return
    end
    local file = vim.uv.fs_realpath(event.match) or event.match
    vim.fn.mkdir(vim.fn.fnamemodify(file, ":p:h"), "p")
  end,
})

local function is_empty_unnamed(buf)
  return vim.api.nvim_buf_is_loaded(buf)
    and vim.bo[buf].buflisted
    and vim.bo[buf].buftype == ""
    and not vim.bo[buf].modified
    and vim.api.nvim_buf_get_name(buf) == ""
    and vim.api.nvim_buf_line_count(buf) == 1
    and vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == ""
end

autocmd("BufWinEnter", {
  group = augroup("replace_empty_buffer"),
  desc = "Let a file buffer replace the empty unnamed one",
  callback = function(event)
    if
      vim.g.SessionLoad == 1
      or vim.bo[event.buf].buftype ~= ""
      or vim.api.nvim_buf_get_name(event.buf) == ""
    then
      return
    end
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if buf ~= event.buf and #vim.fn.win_findbuf(buf) == 0 and is_empty_unnamed(buf) then
        pcall(vim.api.nvim_buf_delete, buf, {})
      end
    end
  end,
})
