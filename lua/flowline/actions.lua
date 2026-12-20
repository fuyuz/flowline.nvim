---Functions bound to the panel keys (see `keymaps` in the config).
local api = vim.api

local M = {}

---@return flowline.Session?, flowline.Node?
local function context()
  return require('flowline').session, require('flowline.panel').node_at_cursor()
end

---Window jumps go to: where flowline was opened (or the last jump went), else the
---previous window, else any code window, else a new split beside the panel.
---@param s flowline.Session
---@return integer
local function target_win(s)
  local panel = require('flowline.panel')
  local tab = api.nvim_get_current_tabpage()
  local function usable(w)
    return w ~= 0
      and api.nvim_win_is_valid(w)
      and not panel.is_panel(w)
      and api.nvim_win_get_tabpage(w) == tab
      and api.nvim_win_get_config(w).relative == ''
  end
  if usable(s.source_win) then
    return s.source_win
  end
  local prev = vim.fn.win_getid(vim.fn.winnr('#'))
  if usable(prev) then
    return prev
  end
  for _, w in ipairs(api.nvim_tabpage_list_wins(tab)) do
    if usable(w) then
      return w
    end
  end
  local position = require('flowline.config').options.panel.position
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  return api.nvim_open_win(buf, false, {
    split = position == 'right' and 'left' or 'right',
    win = panel.win() or 0,
  })
end

---@param s flowline.Session
---@param uri string
---@param range lsp.Range
---@param stay boolean Keep the cursor in the panel.
local function show(s, uri, range, stay)
  local panel_win = api.nvim_get_current_win()
  local bufnr = require('flowline.compat').uri_to_bufnr(uri)
  local ok, err = pcall(vim.fn.bufload, bufnr)
  if not ok then
    vim.notify('flowline: ' .. tostring(err), vim.log.levels.ERROR)
    return
  end
  vim.bo[bufnr].buflisted = true

  local win = target_win(s)
  api.nvim_set_current_win(win)
  vim.cmd("normal! m'") -- jumplist: <C-o> goes back
  api.nvim_win_set_buf(win, bufnr)
  local pos = range.start
  local text = api.nvim_buf_get_lines(bufnr, pos.line, pos.line + 1, false)[1] or ''
  local col_ok, col = pcall(vim.str_byteindex, text, s.position_encoding, pos.character, false)
  local line = math.min(pos.line + 1, api.nvim_buf_line_count(bufnr))
  api.nvim_win_set_cursor(win, { line, col_ok and col or 0 })
  vim.cmd('normal! zv')
  s.source_win = win
  if stay and api.nvim_win_is_valid(panel_win) then
    api.nvim_set_current_win(panel_win)
  end
end

---Jumps to the definition of the function under the cursor.
function M.jump()
  local s, node = context()
  if s and node then
    show(s, node.uri, node.selectionRange, false)
  end
end

---Shows the definition, keeping the cursor in the panel.
function M.preview()
  local s, node = context()
  if s and node then
    show(s, node.uri, node.selectionRange, true)
  end
end

---Jumps to where the call that led to this node is. Roots: to the definition.
function M.jump_call_site()
  local s, node = context()
  if not s or not node then
    return
  end
  if node.call_uri and node.call_ranges[1] then
    show(s, node.call_uri, node.call_ranges[1], false)
  else
    show(s, node.uri, node.selectionRange, false)
  end
end

---Expands or collapses the node.
function M.toggle()
  local s, node = context()
  if not s or not node then
    return
  end
  if node.expanded then
    node.expanded = false
    s.on_change()
  else
    require('flowline.loader').expand(s, node)
  end
end

---Expands the node; when it is already expanded, moves to its first child.
function M.expand()
  local s, node = context()
  if not s or not node then
    return
  end
  if node.expanded and node.children[1] then
    require('flowline.panel').set_cursor(node.children[1])
  else
    require('flowline.loader').expand(s, node)
  end
end

---Collapses the node; when it is already collapsed (or a leaf), moves to its parent.
function M.collapse()
  local s, node = context()
  if not s or not node then
    return
  end
  if node.expanded and require('flowline.tree').expandable(node) then
    node.expanded = false
    s.on_change()
  elseif node.parent then
    require('flowline.panel').set_cursor(node.parent)
  end
end

function M.depth_increase()
  local s = context()
  if s then
    require('flowline.loader').set_depth(s, s.depth + 1)
  end
end

function M.depth_decrease()
  local s = context()
  if s then
    require('flowline.loader').set_depth(s, s.depth - 1)
  end
end

function M.switch_direction()
  require('flowline').switch_direction()
end

function M.toggle_follow()
  require('flowline').set_follow()
end

---Makes the node under the cursor the root.
function M.reroot()
  local _, node = context()
  if node then
    require('flowline').reroot(node)
  end
end

function M.refresh()
  require('flowline').refresh()
end

function M.close()
  require('flowline.panel').close()
end

---Lists the panel keys.
function M.help()
  local keymaps = require('flowline.config').options.keymaps
  local keys = vim.tbl_keys(keymaps)
  table.sort(keys)
  local chunks = { { 'flowline keys\n', 'Title' } }
  for _, lhs in ipairs(keys) do
    local rhs = keymaps[lhs]
    if rhs then
      local name = type(rhs) == 'string' and rhs:gsub('_', ' ') or '(function)'
      table.insert(chunks, { ('%-9s'):format(lhs), 'Special' })
      table.insert(chunks, { name .. '\n' })
    end
  end
  api.nvim_echo(chunks, false, {})
end

return M
