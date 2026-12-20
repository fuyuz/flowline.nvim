---Node model and tree operations. No LSP requests, no UI.
local compat = require('flowline.compat')

local M = {}

---@class flowline.Node
---@field id integer Unique for the whole Neovim session.
---@field key string Identity of the function (see `M.key()`).
---@field item lsp.CallHierarchyItem As returned by the server; sent back unchanged.
---@field name string
---@field detail? string
---@field kind integer
---@field uri string
---@field fname? string Normalized file name of `uri` (`nil` when not a file).
---@field range lsp.Range
---@field selectionRange lsp.Range
---@field call_uri? string File that `call_ranges` are in. `nil` for roots.
---@field call_fname? string Normalized file name of `call_uri`.
---@field call_ranges lsp.Range[] `fromRanges` of the call that led to this node.
---@field depth integer 0 for roots.
---@field loaded boolean Children have been fetched.
---@field expanded boolean Children are visible.
---@field loading boolean A request for the children is in flight.
---@field recursive boolean The function already appears among the ancestors.
---@field error? string The last request for the children failed.
---@field omitted integer Calls left out because of `max_nodes`.
---@field children flowline.Node[]
---@field parent? flowline.Node

---@class flowline.Tree
---@field direction flowline.Direction
---@field roots flowline.Node[]
---@field count integer Number of nodes.

local next_id = 0

---@param uri? string
---@return string?
local function fname_of(uri)
  if uri and vim.startswith(uri, 'file:') then
    return vim.fs.normalize(compat.uri_to_fname(uri))
  end
end

---@param uri string
---@return string
local function normalize_uri(uri)
  local fname = fname_of(uri)
  return fname and compat.uri_from_fname(fname) or uri
end

---Identity of the function an item points to: its file and the start of its name.
---@param item lsp.CallHierarchyItem
---@return string
function M.key(item)
  local s = item.selectionRange.start
  return ('%s#%d:%d'):format(normalize_uri(item.uri), s.line, s.character)
end

---@param item lsp.CallHierarchyItem
---@param parent? flowline.Node
---@param call? flowline.Call
---@param direction flowline.Direction
---@return flowline.Node
local function new_node(item, parent, call, direction)
  next_id = next_id + 1
  local call_uri
  if parent then
    call_uri = direction == 'outgoing' and parent.uri or item.uri
  end
  return {
    id = next_id,
    key = M.key(item),
    item = item,
    name = item.name,
    detail = item.detail,
    kind = item.kind,
    uri = item.uri,
    fname = fname_of(item.uri),
    range = item.range,
    selectionRange = item.selectionRange,
    call_uri = call_uri,
    call_fname = fname_of(call_uri),
    call_ranges = call and call.ranges or {},
    depth = parent and parent.depth + 1 or 0,
    loaded = false,
    expanded = false,
    loading = false,
    recursive = false,
    omitted = 0,
    children = {},
    parent = parent,
  }
end

---@param items lsp.CallHierarchyItem[]
---@param direction flowline.Direction
---@return flowline.Tree
function M.new(items, direction)
  local roots = {}
  for _, item in ipairs(items) do
    table.insert(roots, new_node(item, nil, nil, direction))
  end
  return { direction = direction, roots = roots, count = #roots }
end

---@param node flowline.Node
---@param key string
---@return boolean
local function has_ancestor(node, key)
  local p = node ---@type flowline.Node?
  while p do
    if p.key == key then
      return true
    end
    p = p.parent
  end
  return false
end

---Sort key of a call: where the call is (so outgoing calls keep the order they have in
---the function body), then where the function is.
---@param call flowline.Call
---@param direction flowline.Direction
local function call_order(call, direction)
  local r = call.ranges[1] or call.item.selectionRange
  local uri = direction == 'incoming' and call.item.uri or ''
  return uri, r.start.line, r.start.character
end

---Replaces the children of `node` with nodes for `calls`.
---@param t flowline.Tree
---@param node flowline.Node
---@param calls flowline.Call[]
---@param max_nodes integer
function M.add_children(t, node, calls, max_nodes)
  local sorted = vim.list_slice(calls)
  table.sort(sorted, function(a, b)
    local au, al, ac = call_order(a, t.direction)
    local bu, bl, bc = call_order(b, t.direction)
    if au ~= bu then
      return au < bu
    elseif al ~= bl then
      return al < bl
    end
    return ac < bc
  end)

  t.count = t.count - M.count_descendants(node)
  node.children = {}
  node.omitted = 0
  for i, call in ipairs(sorted) do
    if t.count >= max_nodes then
      node.omitted = #sorted - i + 1
      break
    end
    local child = new_node(call.item, node, call, t.direction)
    if has_ancestor(node, child.key) then
      child.recursive = true
      child.loaded = true
    end
    table.insert(node.children, child)
    t.count = t.count + 1
  end
  node.loaded = true
  node.loading = false
  node.error = nil
end

---@param node flowline.Node
---@return integer
function M.count_descendants(node)
  local n = 0
  for _, c in ipairs(node.children) do
    n = n + 1 + M.count_descendants(c)
  end
  return n
end

---Whether the node can show children (now or after loading).
---@param node flowline.Node
---@return boolean
function M.expandable(node)
  if node.recursive then
    return false
  end
  return not node.loaded or #node.children > 0 or node.omitted > 0
end

---Calls `fn` on every node, parents before children, collapsed subtrees included.
---@param t flowline.Tree
---@param fn fun(node: flowline.Node)
function M.walk(t, fn)
  local function visit(node)
    fn(node)
    for _, c in ipairs(node.children) do
      visit(c)
    end
  end
  for _, r in ipairs(t.roots) do
    visit(r)
  end
end

---Sets `expanded = false` on `node` and all its descendants.
---@param node flowline.Node
function M.collapse_all(node)
  node.expanded = false
  for _, c in ipairs(node.children) do
    M.collapse_all(c)
  end
end

---The shallowest node for the function `key`, collapsed subtrees included.
---@param t flowline.Tree
---@param key string
---@return flowline.Node?
function M.find_by_key(t, key)
  local level = vim.list_slice(t.roots)
  while #level > 0 do
    local next_level = {}
    for _, node in ipairs(level) do
      if node.key == key then
        return node
      end
      vim.list_extend(next_level, node.children)
    end
    level = next_level
  end
end

---Path of a node from its root, as keys: survives rebuilding the tree.
---@param node flowline.Node
---@return string
function M.path(node)
  local keys = {}
  local p = node ---@type flowline.Node?
  while p do
    table.insert(keys, 1, p.key)
    p = p.parent
  end
  return table.concat(keys, '\n')
end

---Whether every ancestor of the node is expanded.
---@param node flowline.Node
---@return boolean
function M.is_visible(node)
  local p = node.parent
  while p do
    if not p.expanded then
      return false
    end
    p = p.parent
  end
  return true
end

---Expands every ancestor of the node, so that it is visible.
---@param node flowline.Node
function M.reveal(node)
  local p = node.parent
  while p do
    p.expanded = true
    p = p.parent
  end
end

return M
