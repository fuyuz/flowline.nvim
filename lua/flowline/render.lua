---Turns a session into buffer lines and highlights. No side effects.
local compat = require('flowline.compat')
local tree = require('flowline.tree')

local M = {}

---@class flowline.Highlight
---@field row integer 0-based
---@field col integer 0-based byte column
---@field end_col integer
---@field group string

---@class flowline.Rendered
---@field lines string[]
---@field highlights flowline.Highlight[]
---@field nodes table<integer, flowline.Node> Node on each line (1-based).
---@field lines_by_id table<integer, integer> Line (1-based) of each visible node.

M.EMPTY = ' Run :Flowline on a function'

---@param uri string
---@param path_display 'basename'|'relative'
---@return string
local function file_name(uri, path_display)
  if not vim.startswith(uri, 'file:') then
    return uri
  end
  local fname = compat.uri_to_fname(uri)
  if path_display == 'relative' then
    return vim.fn.fnamemodify(fname, ':.')
  end
  return vim.fs.basename(fname)
end

---@param node flowline.Node
---@param icons flowline.Icons
---@return string icon, string group
local function marker(node, icons)
  -- A collapsed node that is loading is being prefetched: it is not waited for.
  if node.loading and node.expanded then
    return icons.loading, 'FlowlineLoading'
  elseif node.error then
    return icons.error, 'FlowlineError'
  elseif node.recursive then
    return icons.recursive, 'FlowlineRecursive'
  elseif not tree.expandable(node) then
    return icons.leaf, 'FlowlineGuide'
  elseif node.expanded then
    return icons.expanded, 'FlowlineMarker'
  end
  return icons.collapsed, 'FlowlineMarker'
end

local MARK_GROUPS = { current = 'FlowlineCurrent', call = 'FlowlineCallSite', near = 'FlowlineNear' }

---@param session? flowline.Session
---@param opts flowline.Config
---@param marks? table<integer, flowline.Mark> Highlights for the cursor position (see `locate.marks()`).
---@return flowline.Rendered
function M.render(session, opts, marks)
  marks = marks or {}
  ---@type flowline.Rendered
  local out = { lines = {}, highlights = {}, nodes = {}, lines_by_id = {} }
  if not session or #session.roots == 0 then
    out.lines[1] = M.EMPTY
    table.insert(out.highlights, { row = 0, col = 0, end_col = #M.EMPTY, group = 'FlowlineFile' })
    return out
  end

  ---Appends one line made of `{ text, group? }` parts.
  ---@param parts [string, string?][]
  ---@param node? flowline.Node
  local function add(parts, node)
    local row = #out.lines
    local text, col = {}, 0
    for _, part in ipairs(parts) do
      local s, group = part[1], part[2]
      if group and #s > 0 then
        table.insert(out.highlights, { row = row, col = col, end_col = col + #s, group = group })
      end
      table.insert(text, s)
      col = col + #s
    end
    out.lines[row + 1] = table.concat(text)
    if node then
      out.nodes[row + 1] = node
      out.lines_by_id[node.id] = row + 1
    end
  end

  ---@param node flowline.Node
  ---@param guide string Guides inherited from the ancestors.
  ---@param connector string `├─`, `└─`, or '' for roots.
  local function visit(node, guide, connector)
    local icon, icon_group = marker(node, opts.icons)
    local name_group = 'FlowlineName'
    if node.recursive then
      name_group = 'FlowlineRecursive'
    elseif node.depth == 0 then
      name_group = 'FlowlineRoot'
    end
    if marks[node.id] then
      name_group = MARK_GROUPS[marks[node.id]]
    end
    local location = ('%s:%d'):format(file_name(node.uri, opts.path_display), node.selectionRange.start.line + 1)
    local parts = {
      { guide .. connector, 'FlowlineGuide' },
      { icon, icon_group },
      { ' ' },
      { node.name, name_group },
      { '  ' },
      { location, 'FlowlineFile' },
    }
    if node.error then
      table.insert(parts, { '  ' })
      table.insert(parts, { (node.error:gsub('\n.*', '')), 'FlowlineError' })
    end
    add(parts, node)

    if not node.expanded then
      return
    end
    local child_guide = connector == '' and guide or guide .. (connector == '├─' and '│ ' or '  ')
    local n = #node.children
    for i, c in ipairs(node.children) do
      local last = i == n and node.omitted == 0
      visit(c, child_guide, last and '└─' or '├─')
    end
    if node.omitted > 0 then
      add({
        { child_guide .. '└─', 'FlowlineGuide' },
        { ('%s %d more (max_nodes)'):format(opts.icons.loading, node.omitted), 'FlowlineLoading' },
      })
    end
  end

  for _, root in ipairs(session.roots) do
    visit(root, '', '')
  end
  return out
end

---Text for the panel's winbar.
---@param session? flowline.Session
---@param follow boolean
---@return string
function M.winbar(session, follow)
  local parts = {}
  if session then
    table.insert(parts, session.direction == 'outgoing' and 'Outgoing' or 'Incoming')
    table.insert(parts, 'depth ' .. session.depth)
    table.insert(parts, session.count .. (session.count == 1 and ' node' or ' nodes'))
    if require('flowline.loader').busy(session) then
      table.insert(parts, 'loading')
    end
  else
    table.insert(parts, 'flowline')
  end
  if follow then
    table.insert(parts, 'follow')
  end
  return ' ' .. table.concat(parts, ' · ')
end

return M
