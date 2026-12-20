---Functions renamed after Neovim 0.11, the oldest supported version.
local M = {}

---@diagnostic disable: deprecated
local uri = vim.uri ---@type table?

---@type fun(uri: string): string
M.uri_to_fname = uri and uri.to_fname or vim.uri_to_fname
---@type fun(path: string): string
M.uri_from_fname = uri and uri.from_fname or vim.uri_from_fname
---@type fun(uri: string): integer
M.uri_to_bufnr = uri and uri.to_buf or vim.uri_to_bufnr

return M
