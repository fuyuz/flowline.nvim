---flowline.nvim: explore function call hierarchies in a side panel.
local api = vim.api
local config = require('flowline.config')

local M = {}

---The tree on screen. Replaced when flowline opens on another function.
---@type flowline.Session?
M.session = nil

---@type boolean? `set_follow()` value; `nil` means `config.options.follow`.
local follow_override = nil

---Ignore answers to older prepare requests (the cursor has moved on).
local prepare_seq = 0

---Lines of the function the cursor was last found in (follow): no request while inside it.
---@type { bufnr: integer, first: integer, last: integer }?
local follow_last = nil

---Where the cursor is in the code (the last code window it was in).
---@type flowline.Cursor?
local cursor_pos = nil

---Marks of the last render, to re-render only when they change.
local last_marks = ''

---Document symbols per buffer, fetched again after the buffer changes.
---@type table<integer, { tick?: integer, pending?: integer, list?: flowline.Symbol[] }>
local symbols = {}

---@param msg string
---@param level? integer
local function notify(msg, level)
  vim.notify('flowline: ' .. msg, level or vim.log.levels.WARN)
end

---Changes options. Optional: flowline works with the defaults.
---@param opts? flowline.Config|table
function M.setup(opts)
  config.setup(opts)
  follow_override = nil
  local panel = package.loaded['flowline.panel']
  if panel then
    panel.forget_width()
  end
end

---Whether the panel follows the cursor in the code.
---@return boolean
function M.following()
  if follow_override ~= nil then
    return follow_override
  end
  return config.options.follow
end

---@param s flowline.Session
---@return table<integer, flowline.Mark>
local function compute_marks(s)
  local cursor = config.options.highlight_cursor and cursor_pos or nil
  return require('flowline.locate').marks(s, cursor, s.current)
end

---@param marks table<integer, flowline.Mark>
---@return string
local function marks_key(marks)
  local parts = {}
  for id, kind in pairs(marks) do
    table.insert(parts, id .. kind)
  end
  table.sort(parts)
  return table.concat(parts, ',')
end

---Highlights for the cursor position, by node id. Used by the panel when it renders.
---@param s flowline.Session
---@return table<integer, flowline.Mark>
function M.marks(s)
  local marks = compute_marks(s)
  last_marks = marks_key(marks)
  return marks
end

local function render_if_marks_changed()
  local s = M.session
  local panel = package.loaded['flowline.panel']
  if s and panel and panel.is_open() and marks_key(compute_marks(s)) ~= last_marks then
    panel.request_render()
  end
end

---The functions of `buf` (see `lsp.symbols()`), as last fetched. Fetches them again when
---the buffer has changed since; the cursor highlights update when they arrive.
---@param buf integer
---@return flowline.Symbol[]?
local function symbols_of(buf)
  local entry = symbols[buf] or {}
  symbols[buf] = entry
  local tick = api.nvim_buf_get_changedtick(buf)
  if entry.tick ~= tick and entry.pending ~= tick then
    local lsp = require('flowline.lsp')
    local client = vim.lsp.get_clients({ bufnr = buf, method = lsp.SYMBOLS })[1]
    if client then
      entry.pending = tick
      lsp.symbols(client, buf, function(err, list)
        if entry.pending ~= tick then
          return
        end
        entry.pending = nil
        entry.tick = tick
        if not err then
          entry.list = list
          if cursor_pos and cursor_pos.buf == buf then
            cursor_pos.symbols = list
            render_if_marks_changed()
          end
        end
      end)
    end
  end
  return entry.list
end

---Records where the cursor is in the code; re-renders when the highlights change.
local function track_cursor()
  local s = M.session
  local panel = package.loaded['flowline.panel']
  if not s or not panel then
    return
  end
  local win = api.nvim_get_current_win()
  if panel.is_panel(win) or api.nvim_win_get_config(win).relative ~= '' then
    return
  end
  local buf = api.nvim_win_get_buf(win)
  local name = api.nvim_buf_get_name(buf)
  if name == '' or vim.bo[buf].buftype ~= '' then
    return
  end
  local line = api.nvim_win_get_cursor(win)[1] - 1
  local list = (config.options.highlight_cursor or M.following()) and symbols_of(buf) or nil
  if cursor_pos and cursor_pos.buf == buf and cursor_pos.line == line and cursor_pos.symbols == list then
    return
  end
  if not (cursor_pos and cursor_pos.buf == buf and cursor_pos.line == line) then
    s.current = nil
  end
  ---@type flowline.Cursor
  cursor_pos = { buf = buf, fname = vim.fs.normalize(name), line = line, symbols = list }
  render_if_marks_changed()
end

local autocmds_done = false

local function ensure_autocmds()
  if autocmds_done then
    return
  end
  autocmds_done = true
  local group = api.nvim_create_augroup('flowline', { clear = true })
  api.nvim_create_autocmd('CursorHold', {
    group = group,
    callback = function()
      M.follow_cursor()
    end,
  })
  api.nvim_create_autocmd({ 'CursorMoved', 'BufEnter', 'WinEnter' }, {
    group = group,
    callback = track_cursor,
  })
  api.nvim_create_autocmd('BufWipeout', {
    group = group,
    callback = function(ev)
      symbols[ev.buf] = nil
    end,
  })
  -- Call relations may have changed: fetch them again from now on.
  api.nvim_create_autocmd('BufWritePost', {
    group = group,
    callback = function(ev)
      for _, client in ipairs(require('flowline.lsp').clients(ev.buf)) do
        require('flowline.loader').clear_cache(client.id)
      end
    end,
  })
  api.nvim_create_autocmd('LspDetach', {
    group = group,
    callback = function(ev)
      local id = ev.data and ev.data.client_id
      if not id then
        return
      end
      -- Only when the client has left its last buffer: reloading a file (`:edit`)
      -- detaches and attaches again at once.
      vim.schedule(function()
        local client = vim.lsp.get_client_by_id(id)
        if not client or next(client.attached_buffers) == nil then
          require('flowline.loader').clear_cache(id)
        end
      end)
    end,
  })
end

---@class flowline.StartOpts
---@field enter boolean Move the cursor to the panel.
---@field depth? integer Global depth; default `config.options.depth`.
---@field paths? table<string, true> Expand exactly these nodes instead of applying the depth.
---@field cursor_path? string Node to put the panel's cursor on.
---@field current? boolean Mark the root as the function under the cursor.

---Replaces the session with a tree for `items` and shows it.
---@param client vim.lsp.Client
---@param bufnr integer
---@param source_win integer
---@param items lsp.CallHierarchyItem[]
---@param direction flowline.Direction
---@param opts flowline.StartOpts
---@return flowline.Session
local function start(client, bufnr, source_win, items, direction, opts)
  local loader = require('flowline.loader')
  local panel = require('flowline.panel')
  local tree = require('flowline.tree')
  ensure_autocmds()

  local old = M.session
  if old then
    loader.cancel(old)
    old.closed = true
  end

  local s = tree.new(items, direction) --[[@as flowline.Session]]
  s.client_id = client.id
  s.position_encoding = client.offset_encoding
  s.bufnr = bufnr
  s.source_win = source_win
  s.depth = opts.depth or config.options.depth
  s.generation = 0
  s.queue = {}
  s.prefetch_queue = {}
  s.requests = {}
  s.inflight = 0
  s.waiters = {}
  s.on_change = panel.request_render
  M.session = s
  track_cursor()
  if opts.current then
    s.current = s.roots[1]
  end

  panel.set_cursor_path(opts.cursor_path or (s.roots[1] and tree.path(s.roots[1])))
  if opts.paths then
    loader.restore(s, opts.paths)
  else
    loader.set_depth(s, s.depth)
  end
  panel.open(opts.enter)
  panel.render()
  return s
end

---`prepareCallHierarchy` at the cursor of `win`; only the latest call gets its answer.
---@param client vim.lsp.Client
---@param win integer
---@param quiet boolean Do not report errors.
---@param cb fun(items: lsp.CallHierarchyItem[])
local function prepare_at(client, win, quiet, cb)
  prepare_seq = prepare_seq + 1
  local seq = prepare_seq
  require('flowline.lsp').prepare(client, win, function(err, items)
    if seq ~= prepare_seq then
      return
    end
    if err then
      if not quiet then
        notify(err, vim.log.levels.ERROR)
      end
      return
    end
    cb(items or {})
  end)
end

---@return vim.lsp.Client?
local function session_client()
  local s = M.session
  local client = s and vim.lsp.get_client_by_id(s.client_id)
  if s and not client then
    notify('the language server of this tree has stopped')
  end
  return client
end

---Opens the panel with the calls of the function under the cursor. In the panel, uses
---the node under the cursor.
---@param opts? { direction?: flowline.Direction }
function M.open(opts)
  opts = opts or {}
  local direction = opts.direction or config.options.direction
  local panel = require('flowline.panel')
  local win = api.nvim_get_current_win()
  if panel.is_panel(win) then
    local node = panel.node_at_cursor()
    if node then
      M.reroot(node, direction)
    end
    return
  end

  local bufnr = api.nvim_win_get_buf(win)
  local client = require('flowline.lsp').clients(bufnr)[1]
  if not client then
    notify('no language server with call hierarchy support in this buffer')
    return
  end
  prepare_at(client, win, false, function(items)
    if #items == 0 then
      notify('no function under the cursor')
      return
    end
    start(client, bufnr, win, items, direction, { enter = config.options.panel.enter, current = M.following() })
  end)
end

---Makes `node` the root of a new tree.
---@param node flowline.Node
---@param direction? flowline.Direction Default: the current direction.
function M.reroot(node, direction)
  local s = M.session
  local client = session_client()
  if not s or not client then
    return
  end
  start(client, s.bufnr, s.source_win, { node.item }, direction or s.direction, { enter = false })
end

---Shows the other direction (incoming/outgoing) for the same roots.
function M.switch_direction()
  local s = M.session
  local client = session_client()
  if not s or not client then
    return
  end
  local items = vim.tbl_map(function(r)
    return r.item
  end, s.roots)
  local direction = s.direction == 'outgoing' and 'incoming' or 'outgoing'
  start(client, s.bufnr, s.source_win, items, direction, { enter = false, depth = s.depth })
end

---Fetches the tree again, keeping the same nodes expanded and the cursor on the same node.
function M.refresh()
  local s = M.session
  local client = session_client()
  if not s or not client then
    return
  end
  local tree = require('flowline.tree')
  local panel = require('flowline.panel')
  local paths = {}
  tree.walk(s, function(node)
    if node.expanded then
      paths[tree.path(node)] = true
    end
  end)
  local cur = panel.node_at_cursor()
  local items = vim.tbl_map(function(r)
    return r.item
  end, s.roots)
  require('flowline.loader').clear_cache(s.client_id)
  start(client, s.bufnr, s.source_win, items, s.direction, {
    enter = false,
    depth = s.depth,
    paths = paths,
    cursor_path = cur and tree.path(cur) or nil,
  })
end

---Sets the global depth of the tree.
---@param depth integer
function M.set_depth(depth)
  if M.session then
    require('flowline.loader').set_depth(M.session, depth)
  end
end

---Turns following the cursor on or off.
---@param enabled? boolean `nil` toggles.
function M.set_follow(enabled)
  if enabled == nil then
    enabled = not M.following()
  end
  follow_override = enabled
  follow_last = nil
  ensure_autocmds()
  require('flowline.panel').request_render()
end

---Follow: shows the function under the cursor of the current window in the tree, or
---makes it the new root. Called on `CursorHold`.
function M.follow_cursor()
  local panel = require('flowline.panel')
  if not M.following() or not panel.is_open() then
    return
  end
  local win = api.nvim_get_current_win()
  if panel.is_panel(win) or api.nvim_win_get_config(win).relative ~= '' then
    return
  end
  local bufnr = api.nvim_win_get_buf(win)
  local lnum = api.nvim_win_get_cursor(win)[1] - 1

  -- The cursor is in (or on a call of) a function of the tree: no request needed.
  track_cursor()
  local s = M.session
  if s and cursor_pos then
    local locate = require('flowline.locate')
    local target = locate.best(locate.find(s, cursor_pos))
    if target then
      require('flowline.loader').reveal(s, target)
      panel.render()
      panel.set_cursor(target)
      return
    end
  end

  local last = follow_last
  if last and last.bufnr == bufnr and lnum >= last.first and lnum <= last.last then
    return
  end
  local client = require('flowline.lsp').clients(bufnr)[1]
  if not client then
    return
  end

  prepare_at(client, win, true, function(items)
    local item = items[1]
    if not item then
      return
    end
    local tree = require('flowline.tree')
    -- Skip later requests while the cursor stays in this function's own body.
    follow_last = nil
    local same_file = vim.startswith(item.uri, 'file:')
      and vim.fs.normalize(require('flowline.compat').uri_to_fname(item.uri))
        == vim.fs.normalize(api.nvim_buf_get_name(bufnr))
    if same_file and lnum >= item.range.start.line and lnum <= item.range['end'].line then
      follow_last = { bufnr = bufnr, first = item.range.start.line, last = item.range['end'].line }
    end

    s = M.session
    local node = s and s.client_id == client.id and tree.find_by_key(s, tree.key(item)) or nil
    if s and node then
      s.current = node
      require('flowline.loader').reveal(s, node)
      panel.render()
      panel.set_cursor(node)
    else
      local direction = s and s.direction or config.options.direction
      start(client, bufnr, win, items, direction, { enter = false, current = true })
    end
  end)
end

---Opens the panel with the current tree, or closes it.
function M.toggle()
  local panel = require('flowline.panel')
  if panel.is_open() then
    panel.close()
  elseif M.session then
    panel.open(config.options.panel.enter)
  else
    M.open()
  end
end

---Moves the cursor to the panel, opening it with the current tree if needed.
function M.focus()
  local panel = require('flowline.panel')
  if not M.session and not panel.is_open() then
    notify('nothing to show yet: run :Flowline on a function')
    return
  end
  panel.open(true)
end

function M.close()
  require('flowline.panel').close()
end

return M
