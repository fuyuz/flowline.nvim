if vim.g.loaded_flowline then
  return
end
vim.g.loaded_flowline = true

local subcommands = { 'outgoing', 'incoming', 'toggle', 'focus', 'refresh', 'close' }

vim.api.nvim_create_user_command('Flowline', function(cmd)
  local flowline = require('flowline')
  local sub = cmd.fargs[1]
  if sub == nil then
    flowline.open()
  elseif sub == 'outgoing' or sub == 'incoming' then
    flowline.open({ direction = sub })
  elseif sub == 'toggle' then
    flowline.toggle()
  elseif sub == 'focus' then
    flowline.focus()
  elseif sub == 'refresh' then
    flowline.refresh()
  elseif sub == 'close' then
    flowline.close()
  else
    vim.notify(('flowline: unknown subcommand %q'):format(sub), vim.log.levels.ERROR)
  end
end, {
  nargs = '?',
  complete = function(lead)
    return vim.tbl_filter(function(s)
      return vim.startswith(s, lead)
    end, subcommands)
  end,
  desc = 'Explore the call hierarchy of the function under the cursor',
})

vim.keymap.set('n', '<Plug>(flowline-outgoing)', '<Cmd>Flowline outgoing<CR>', {
  desc = 'Show outgoing calls of the function under the cursor',
})
vim.keymap.set('n', '<Plug>(flowline-incoming)', '<Cmd>Flowline incoming<CR>', {
  desc = 'Show incoming calls of the function under the cursor',
})
vim.keymap.set('n', '<Plug>(flowline-toggle)', '<Cmd>Flowline toggle<CR>', {
  desc = 'Open or close the flowline panel',
})
vim.keymap.set('n', '<Plug>(flowline-focus)', '<Cmd>Flowline focus<CR>', {
  desc = 'Move the cursor to the flowline panel',
})
