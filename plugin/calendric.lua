if vim.g.loaded_calendric then
  return
end
vim.g.loaded_calendric = true

vim.api.nvim_create_user_command("Calendric", function(cmd)
  require("calendric").command(cmd.args)
end, {
  nargs = "*",
  complete = function(lead, line)
    local list = require("calendric").complete(lead, line)
    table.sort(list)
    return list
  end,
})

-- Restore the saved calendar window when a session is loaded
vim.api.nvim_create_autocmd("SessionLoadPost", {
  group = vim.api.nvim_create_augroup("calendric_session", { clear = true }),
  callback = function()
    require("calendric").restore_session()
  end,
})
