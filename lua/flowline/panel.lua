---The panel: window and buffer lifecycle, rendering into the buffer.
local api = vim.api
local config = require('flowline.config')
local render = require('flowline.render')

local M = {}

local ns = api.nvim_create_namespace('flowline')

local state = {
  buf = nil, ---@type integer?
  win = nil, ---@type integer?
  augroup = nil, ---@type integer?
  width = nil, ---@type integer? Width the user resized the panel to.
  nodes = {}, ---@type table<integer, flowline.Node>
  lines_by_id = {}, ---@type table<integer, integer>
  pending = false,
  cursor_path = nil, ---@type string? Put the cursor on the node with this path once it is shown.
}

---@return flowline.Session?
local function session()
  return require('flowline').session
end

---@param win integer
---@param opts table<string, any>
local function set_local(win, opts)
  for k, v in pairs(opts) do
    api.nvim_set_option_value(k, v, { scope = 'local', win = win })
  end
end

---@return integer
local function width()
  if state.width then
    return state.width
  end
  local w = config.options.panel.width
  if w < 1 then
    w = math.floor(vim.o.columns * w + 0.5)
  end
  return math.max(10, math.min(w, vim.o.columns - 10))
end

---@param buf integer
local function set_keymaps(buf)
  for lhs, rhs in pairs(config.options.keymaps) do
    if rhs then
      local fn = rhs
      local desc = type(rhs) == 'string' and ('flowline: ' .. rhs:gsub('_', ' ')) or 'flowline'
      if type(rhs) == 'string' then
        fn = function()
          require('flowline.actions')[rhs]()
        end
      end
      vim.keymap.set('n', lhs, fn, { buffer = buf, nowait = true, silent = true, desc = desc })
    end
  end
end

---The panel buffer, created on first use.
---@return integer
function M.buf()
  if state.buf and api.nvim_buf_is_valid(state.buf) then
    return state.buf
  end
  require('flowline.highlights').setup()
  local buf = api.nvim_create_buf(false, true)
  state.buf = buf
  vim.bo[buf].bufhidden = 'hide'
  vim.bo[buf].swapfile = false
  vim.bo[buf].modifiable = false
  vim.bo[buf].undolevels = -1
  api.nvim_buf_set_name(buf, 'flowline://tree')
  set_keymaps(buf)
  -- Last, so that ftplugin/flowline.lua and FileType autocmds can override the above.
  vim.bo[buf].filetype = 'flowline'
  return buf
end

---Forgets the width the panel was resized to, so that `panel.width` applies again.
function M.forget_width()
  state.width = nil
end

---@return integer?
function M.win()
  if state.win and api.nvim_win_is_valid(state.win) then
    return state.win
  end
  state.win = nil
end

---Whether the panel is open in the current tab page.
---@return boolean
function M.is_open()
  local win = M.win()
  return win ~= nil and api.nvim_win_get_tabpage(win) == api.nvim_get_current_tabpage()
end

---@param win integer
---@return boolean
function M.is_panel(win)
  return win == M.win()
end

---Ordinary (not floating) windows of a tab page, without the panel.
---@param tab integer
---@return integer[]
local function code_wins(tab)
  return vim.tbl_filter(function(w)
    return w ~= state.win and api.nvim_win_get_config(w).relative == ''
  end, api.nvim_tabpage_list_wins(tab))
end

local function forget_win()
  if state.augroup then
    pcall(api.nvim_del_augroup_by_id, state.augroup)
  end
  state.augroup = nil
  state.win = nil
end

---Turns the panel window into an ordinary window with an empty buffer. For when it is
---the last window and cannot be closed.
local function release()
  local win = M.win()
  if not win then
    return
  end
  forget_win()
  set_local(win, { winfixbuf = false, winfixwidth = false, winbar = '' })
  api.nvim_win_set_buf(win, api.nvim_create_buf(true, false))
end

---@param win integer
local function watch(win)
  state.augroup = api.nvim_create_augroup('flowline-panel', { clear = true })
  api.nvim_create_autocmd('WinClosed', {
    group = state.augroup,
    callback = function(ev)
      if tonumber(ev.match) == win then
        state.width = api.nvim_win_get_width(win)
        forget_win()
        return
      end
      -- Another window closed: do not leave the panel alone in its tab page.
      vim.schedule(function()
        local w = M.win()
        if w and #code_wins(api.nvim_win_get_tabpage(w)) == 0 then
          release()
        end
      end)
    end,
  })
  api.nvim_create_autocmd('QuitPre', {
    group = state.augroup,
    callback = function()
      -- `:q` in the last code window: close the panel first, so Neovim quits.
      local cur = api.nvim_get_current_win()
      if cur ~= win and M.is_open() then
        local wins = code_wins(api.nvim_get_current_tabpage())
        if #wins == 1 and wins[1] == cur then
          M.close()
        end
      end
    end,
  })
  api.nvim_create_autocmd('WinResized', {
    group = state.augroup,
    callback = function()
      if vim.tbl_contains(vim.v.event.windows or {}, win) and api.nvim_win_is_valid(win) then
        state.width = api.nvim_win_get_width(win)
      end
    end,
  })
end

---Opens the panel at the edge of the screen in the current tab page. Moves it here when
---it is open in another tab page.
---@param enter boolean Move the cursor to the panel.
function M.open(enter)
  if M.is_open() then
    if enter then
      api.nvim_set_current_win(state.win)
    end
    return
  end
  M.close()
  local buf = M.buf()
  local win = api.nvim_open_win(buf, enter, {
    split = config.options.panel.position,
    win = -1,
    width = width(),
  })
  state.win = win
  set_local(win, {
    number = false,
    relativenumber = false,
    signcolumn = 'no',
    foldcolumn = '0',
    statuscolumn = '',
    colorcolumn = '',
    wrap = false,
    list = false,
    spell = false,
    foldenable = false,
    cursorline = true,
    winfixwidth = true,
    winfixbuf = true,
  })
  -- Again, now that 'winfixwidth' is set: 'equalalways' may have evened it out.
  api.nvim_win_set_config(win, { width = width() })
  watch(win)
  M.render()
end

function M.close()
  local win = M.win()
  if not win then
    return
  end
  state.width = api.nvim_win_get_width(win)
  if #api.nvim_list_wins() == 1 then
    release()
    return
  end
  forget_win()
  api.nvim_win_close(win, true)
end

---The node on the cursor line of the panel.
---@return flowline.Node?
function M.node_at_cursor()
  local win = M.win()
  if not win then
    return nil
  end
  return state.nodes[api.nvim_win_get_cursor(win)[1]]
end

---Moves the panel's cursor to a visible node (does not focus the panel).
---@param node flowline.Node
---@return boolean found
function M.set_cursor(node)
  local win = M.win()
  local lnum = state.lines_by_id[node.id]
  if win and lnum then
    api.nvim_win_set_cursor(win, { lnum, 0 })
    return true
  end
  return false
end

---After the next render, put the cursor on the node with this path (see `tree.path()`).
---@param path? string
function M.set_cursor_path(path)
  state.cursor_path = path
end

---Line to put the cursor on after rendering: the node it was on, or its nearest visible
---ancestor.
---@param before? flowline.Node
---@param out flowline.Rendered
---@return integer?
local function cursor_line(before, out)
  if state.cursor_path then
    for lnum, node in pairs(out.nodes) do
      if require('flowline.tree').path(node) == state.cursor_path then
        state.cursor_path = nil
        return lnum
      end
    end
  end
  local p = before
  while p do
    if out.lines_by_id[p.id] then
      return out.lines_by_id[p.id]
    end
    p = p.parent
  end
end

function M.render()
  state.pending = false
  local buf = state.buf
  if not buf or not api.nvim_buf_is_valid(buf) then
    return
  end
  local s = session()
  local out = render.render(s, config.options, s and require('flowline').marks(s) or nil)
  local before = M.node_at_cursor()

  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, out.lines)
  vim.bo[buf].modifiable = false
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, h in ipairs(out.highlights) do
    api.nvim_buf_set_extmark(buf, ns, h.row, h.col, { end_col = h.end_col, hl_group = h.group })
  end
  state.nodes = out.nodes
  state.lines_by_id = out.lines_by_id

  local win = M.win()
  if win then
    local lnum = cursor_line(before, out)
    if lnum then
      api.nvim_win_set_cursor(win, { lnum, 0 })
    end
    local bar = render.winbar(s, require('flowline').following())
    set_local(win, { winbar = bar:gsub('%%', '%%%%') })
  end
end

---Renders once in the next event-loop tick, however many times it is called before.
function M.request_render()
  if state.pending then
    return
  end
  state.pending = true
  vim.schedule(M.render)
end

return M
