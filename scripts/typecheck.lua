-- Type-checks lua/ with lua-language-server, with Neovim's runtime as a library.
-- Run with: nvim --clean --headless -l scripts/typecheck.lua [lua-language-server]
local luals = _G.arg[1] or 'lua-language-server'
local dir = vim.fn.tempname()
vim.fn.mkdir(dir, 'p')
local config = dir .. '/luarc.json'
vim.fn.writefile({
  vim.json.encode({
    ['runtime.version'] = 'LuaJIT',
    ['runtime.path'] = { 'lua/?.lua', 'lua/?/init.lua' },
    ['diagnostics.globals'] = { 'vim' },
    ['workspace.checkThirdParty'] = false,
    ['workspace.library'] = { vim.env.VIMRUNTIME .. '/lua' },
  }),
}, config)

local result = vim
  .system({ luals, '--check=lua', '--checklevel=Warning', '--configpath=' .. config, '--logpath=' .. dir }, { text = true })
  :wait()
local out = (result.stdout or '') .. (result.stderr or '')
io.write(out, '\n')
-- Older LuaLS versions exit with 0 even when they find problems.
local ok = result.code == 0 and not out:find('%d+ problems found')
os.exit(ok and 0 or 1)
