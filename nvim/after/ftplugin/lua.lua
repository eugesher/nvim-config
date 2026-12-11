vim.bo.formatexpr = "v:lua.require'conform'.formatexpr()"

vim.b.undo_ftplugin =
  table.concat(vim.list_extend({ vim.b.undo_ftplugin }, { "setlocal formatexpr<" }), "|")
