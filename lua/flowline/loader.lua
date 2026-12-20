---Turns LSP results into tree nodes: cache, request queue, generations, depth.
local config = require('flowline.config')
local lsp = require('flowline.lsp')
local tree = require('flowline.tree')

local M = {}

---@class flowline.Session: flowline.Tree
---@field client_id integer All requests go to the client that answered prepare.
---@field position_encoding 'utf-8'|'utf-16'|'utf-32'
---@field bufnr integer Buffer flowline was opened from.
---@field source_win integer Window flowline was opened from; where jumps go.
---@field depth integer Global depth: nodes with `depth < session.depth` are expanded.
---@field generation integer Bumped by `M.cancel()`; older responses are dropped.
---@field current? flowline.Node Found by follow with a request (the cursor was in no node's range).
---@field queue flowline.Node[] Nodes waiting for a request slot.
---@field requests table<integer, true> Request ids in flight.
---@field inflight integer
---@field waiters table<integer, fun()[]> Callbacks per node id, run when its children arrive.
---@field on_change fun() Called after every change to the tree.
---@field closed? boolean The session was replaced.

---Calls already fetched: `cache[client_id]["<direction>|<key>"]`.
---@type table<integer, table<string, flowline.Call[]>>
M.cache = {}

---@param s flowline.Session
---@param node flowline.Node
---@return flowline.Call[]?
local function cached(s, node)
  local c = M.cache[s.client_id]
  return c and c[s.direction .. '|' .. node.key]
end

---@param s flowline.Session
---@param node flowline.Node
---@param calls flowline.Call[]
local function store(s, node, calls)
  M.cache[s.client_id] = M.cache[s.client_id] or {}
  M.cache[s.client_id][s.direction .. '|' .. node.key] = calls
end

---Adds the children, and marks those the cache knows to call nothing as loaded leaves,
---so that they are not drawn as expandable.
---@param s flowline.Session
---@param node flowline.Node
---@param calls flowline.Call[]
local function add_children(s, node, calls)
  tree.add_children(s, node, calls, config.options.max_nodes)
  for _, c in ipairs(node.children) do
    local known = not c.loaded and cached(s, c)
    if known and #known == 0 then
      c.loaded = true
    end
  end
end

---Forgets fetched calls, of one client or of all.
---@param client_id? integer
function M.clear_cache(client_id)
  if client_id then
    M.cache[client_id] = nil
  else
    M.cache = {}
  end
end

---@param s flowline.Session
---@param node flowline.Node
local function finish(s, node)
  local waiters = s.waiters[node.id] or {}
  s.waiters[node.id] = nil
  for _, fn in ipairs(waiters) do
    fn()
  end
end

local pump

---@param s flowline.Session
---@param node flowline.Node
local function send(s, node)
  local client = vim.lsp.get_client_by_id(s.client_id)
  if not client then
    node.loading = false
    node.error = 'language server stopped'
    finish(s, node)
    return
  end
  local gen = s.generation
  local done = false
  local id ---@type integer?
  s.inflight = s.inflight + 1
  id = lsp.calls(client, s.direction, node.item, s.bufnr, function(err, calls)
    done = true
    if id then
      s.requests[id] = nil
    end
    if s.closed or s.generation ~= gen then
      return
    end
    s.inflight = s.inflight - 1
    node.loading = false
    if err then
      node.error = err
    else
      store(s, node, calls)
      add_children(s, node, calls)
    end
    finish(s, node)
    s.on_change()
    -- The response may come synchronously (in-process servers): leave the loop to pump().
    vim.schedule(function()
      pump(s)
    end)
  end)
  if id and not done then
    s.requests[id] = true
  end
end

---Sends queued requests while there are free slots.
---@param s flowline.Session
function pump(s)
  if s.closed then
    return
  end
  while s.inflight < config.options.max_concurrent_requests and #s.queue > 0 do
    send(s, table.remove(s.queue, 1))
  end
end

---Makes sure the children of `node` are loaded, then calls `on_done` (unless the session
---is replaced or cancelled first). Uses the cache when it can.
---@param s flowline.Session
---@param node flowline.Node
---@param on_done? fun()
function M.load(s, node, on_done)
  if node.loaded then
    if on_done then
      on_done()
    end
    return
  end
  if not node.loading then
    local calls = cached(s, node)
    if calls then
      add_children(s, node, calls)
      if on_done then
        on_done()
      end
      return
    end
  end
  if on_done then
    s.waiters[node.id] = s.waiters[node.id] or {}
    table.insert(s.waiters[node.id], on_done)
  end
  if node.loading then
    return
  end
  node.loading = true
  node.error = nil
  table.insert(s.queue, node)
  pump(s)
  s.on_change()
end

---Drops queued and in-flight requests. Callbacks waiting for them are never called.
---@param s flowline.Session
function M.cancel(s)
  for id in pairs(s.requests) do
    lsp.cancel(s.client_id, id)
  end
  s.requests = {}
  s.queue = {}
  s.inflight = 0
  s.waiters = {}
  s.generation = s.generation + 1
  tree.walk(s, function(node)
    node.loading = false
  end)
end

---Expands `node` and, as their children arrive, its descendants down to `s.depth`.
---@param s flowline.Session
---@param node flowline.Node
local function expand_to_depth(s, node)
  if node.recursive then
    return
  end
  node.expanded = true
  M.load(s, node, function()
    for _, c in ipairs(node.children) do
      if c.depth < s.depth then
        expand_to_depth(s, c)
      else
        tree.collapse_all(c)
      end
    end
  end)
end

---Sets the global depth: nodes above it are expanded (loaded when needed), the others
---collapsed. Loaded children are kept, so decreasing the depth sends no request.
---@param s flowline.Session
---@param depth integer
function M.set_depth(s, depth)
  s.depth = math.max(1, math.min(depth, config.options.max_depth))
  for _, root in ipairs(s.roots) do
    if root.depth < s.depth then
      expand_to_depth(s, root)
    else
      tree.collapse_all(root)
    end
  end
  s.on_change()
end

---Expands one node, loading its children when needed.
---@param s flowline.Session
---@param node flowline.Node
---@param on_done? fun()
function M.expand(s, node, on_done)
  if not tree.expandable(node) then
    return
  end
  node.expanded = true
  M.load(s, node, on_done)
  s.on_change()
end

---Expands the nodes whose paths are in `paths`, loading what is needed. For refresh.
---@param s flowline.Session
---@param paths table<string, true>
function M.restore(s, paths)
  local function visit(node, path)
    if not paths[path] or node.recursive then
      return
    end
    node.expanded = true
    M.load(s, node, function()
      for _, c in ipairs(node.children) do
        visit(c, path .. '\n' .. c.key)
      end
    end)
  end
  for _, root in ipairs(s.roots) do
    visit(root, root.key)
  end
  s.on_change()
end

return M
