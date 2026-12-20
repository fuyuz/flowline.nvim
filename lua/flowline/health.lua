local M = {}

function M.check()
  local health = vim.health
  local config = require('flowline.config')
  local lsp = require('flowline.lsp')

  health.start('flowline')

  if vim.fn.has('nvim-0.11') == 1 then
    health.ok('Neovim ' .. tostring(vim.version()))
  else
    health.error('Neovim 0.11 or later is required')
  end

  local unknown = config.unknown_keys(config.user_opts)
  if #unknown > 0 then
    health.warn('Unknown options in setup(): ' .. table.concat(unknown, ', '))
  else
    health.ok('Configuration is valid')
  end

  health.start('flowline: language servers of the current buffer')
  -- :checkhealth runs in a new tab page; the buffer before it is the alternate one.
  local bufnr = vim.fn.bufnr('#')
  if bufnr < 1 or not vim.api.nvim_buf_is_valid(bufnr) then
    bufnr = vim.api.nvim_get_current_buf()
  end
  local clients = vim.lsp.get_clients({ bufnr = bufnr })
  if #clients == 0 then
    health.info('No language server is attached to the current buffer')
    return
  end
  for _, client in ipairs(clients) do
    if client:supports_method(lsp.PREPARE, bufnr) then
      health.ok(('%s supports call hierarchy'):format(client.name))
    else
      health.warn(('%s does not support call hierarchy'):format(client.name))
    end
  end
end

return M
