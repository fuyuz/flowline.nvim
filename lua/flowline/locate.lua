---Finds the nodes at a position in the code, from the ranges the tree already has.
---No LSP requests, no UI.
local tree = require('flowline.tree')

local M = {}

---@class flowline.Cursor
---@field buf integer
---@field fname string Normalized file name.
---@field line integer 0-based
---@field symbols? flowline.Symbol[] Functions of the file, when the server lists them.

---@alias flowline.Mark 'current'|'call'|'near'

---@param range lsp.Range
---@param line integer
local function contains(range, line)
  return range.start.line <= line and line <= range['end'].line
end

---@class flowline.Found
---@field current flowline.Node[] Nodes of the innermost function the cursor is in.
---@field calls flowline.Node[] Nodes of the functions called on the cursor line.

---@param t flowline.Tree
---@param cursor flowline.Cursor
---@return flowline.Found
function M.find(t, cursor)
  local best, best_size = nil, math.huge
  local inside = {} ---@type flowline.Node[]
  local calls = {} ---@type flowline.Node[]
  tree.walk(t, function(node)
    if node.fname == cursor.fname and contains(node.range, cursor.line) then
      local size = node.range['end'].line - node.range.start.line
      if size < best_size then
        best, best_size = node.key, size
      end
      table.insert(inside, node)
    end
    if node.call_fname == cursor.fname then
      for _, r in ipairs(node.call_ranges) do
        if contains(r, cursor.line) then
          -- Outgoing: the node is the callee. Incoming: the node is the caller, and the
          -- function called on this line is its parent.
          local callee = t.direction == 'outgoing' and node or node.parent
          if callee then
            table.insert(calls, callee)
          end
          break
        end
      end
    end
  end)
  local current = M.by_symbols(t, cursor) or vim.tbl_filter(function(node)
    return node.key == best
  end, inside)
  return { current = current, calls = calls }
end

---Nodes of the innermost function around the cursor that is in the tree, using the
---document symbols. `nil` when there are no symbols or none of them is in the tree.
---@param t flowline.Tree
---@param cursor flowline.Cursor
---@return flowline.Node[]?
function M.by_symbols(t, cursor)
  if not cursor.symbols then
    return nil
  end
  local around = vim.tbl_filter(function(sym)
    return sym.first <= cursor.line and cursor.line <= sym.last
  end, cursor.symbols)
  if #around == 0 then
    return nil
  end
  table.sort(around, function(a, b)
    return a.last - a.first < b.last - b.first
  end)
  -- Nodes of this file by the line of their name.
  local by_line = {} ---@type table<integer, flowline.Node[]>
  tree.walk(t, function(node)
    if node.fname == cursor.fname then
      local line = node.selectionRange.start.line
      by_line[line] = by_line[line] or {}
      table.insert(by_line[line], node)
    end
  end)
  for _, sym in ipairs(around) do
    local nodes = by_line[sym.line]
    if nodes then
      local named = vim.tbl_filter(function(node)
        return node.name == sym.name
      end, nodes)
      return #named > 0 and named or nodes
    end
  end
  return nil
end

---The node of `found` to select: the shallowest call on the line, else the shallowest
---node of the function.
---@param found flowline.Found
---@return flowline.Node?
function M.best(found)
  local function shallowest(nodes)
    local pick ---@type flowline.Node?
    for _, n in ipairs(nodes) do
      if not pick or n.depth < pick.depth then
        pick = n
      end
    end
    return pick
  end
  return shallowest(found.calls) or shallowest(found.current)
end

local RANK = { current = 3, call = 2, near = 1 }

---Marks for the visible nodes. A node hidden in a collapsed subtree marks its nearest
---visible ancestor as `near`.
---@param t flowline.Tree
---@param cursor? flowline.Cursor
---@param extra? flowline.Node Also marked as `current`.
---@return table<integer, flowline.Mark>
function M.marks(t, cursor, extra)
  local marks = {} ---@type table<integer, flowline.Mark>
  ---@param node flowline.Node
  ---@param kind flowline.Mark
  local function mark(node, kind)
    local target = node ---@type flowline.Node?
    if not tree.is_visible(node) then
      kind = 'near'
      repeat
        target = target and target.parent
      until not target or tree.is_visible(target)
    end
    if target and (not marks[target.id] or RANK[kind] > RANK[marks[target.id]]) then
      marks[target.id] = kind
    end
  end
  if cursor then
    local found = M.find(t, cursor)
    for _, n in ipairs(found.current) do
      mark(n, 'current')
    end
    for _, n in ipairs(found.calls) do
      mark(n, 'call')
    end
  end
  if extra then
    mark(extra, 'current')
  end
  return marks
end

return M
