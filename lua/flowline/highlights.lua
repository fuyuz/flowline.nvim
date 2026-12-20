local M = {}

M.links = {
  FlowlineRoot = 'Title',
  FlowlineName = 'Function',
  FlowlineFile = 'Comment',
  FlowlineGuide = 'NonText',
  FlowlineMarker = 'Special',
  FlowlineRecursive = 'DiagnosticWarn',
  FlowlineLoading = 'Comment',
  FlowlineError = 'DiagnosticError',
  FlowlineCurrent = 'CursorLineNr',
  FlowlineCallSite = 'Search',
  FlowlineNear = 'Underlined',
}

local done = false

---Defines the highlight groups as default links, again after every colorscheme change.
function M.setup()
  for name, link in pairs(M.links) do
    vim.api.nvim_set_hl(0, name, { link = link, default = true })
  end
  if not done then
    done = true
    vim.api.nvim_create_autocmd('ColorScheme', {
      group = vim.api.nvim_create_augroup('flowline-highlights', { clear = true }),
      callback = M.setup,
    })
  end
end

return M
