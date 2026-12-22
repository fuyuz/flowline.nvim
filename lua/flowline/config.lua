local M = {}

---@alias flowline.Direction 'outgoing'|'incoming'

---@class flowline.PanelConfig
---@field position 'right'|'left' Side of the screen the panel opens on.
---@field width number Width in columns, or a fraction of the screen below 1.
---@field enter boolean Move the cursor to the panel when flowline opens.

---@class flowline.Icons
---@field expanded string
---@field collapsed string
---@field leaf string
---@field recursive string
---@field loading string
---@field error string

---@class flowline.Config
---@field direction flowline.Direction Direction used by `:Flowline` without an argument.
---@field depth integer Levels shown below the root when a tree opens.
---@field max_depth integer `+` stops at this depth.
---@field max_nodes integer Stop adding nodes once the tree has this many.
---@field max_concurrent_requests integer Requests in flight at once.
---@field prefetch boolean Load one level below the expanded nodes, so that collapsed nodes show whether they call anything.
---@field follow boolean Follow the cursor in the code.
---@field highlight_cursor boolean Highlight the nodes at the cursor position in the code.
---@field path_display 'basename'|'relative' How file names are shown.
---@field panel flowline.PanelConfig
---@field icons flowline.Icons
---@field keymaps table<string, string|fun()|false> Panel keys: an action name, a function, or `false`.

---Names of the actions panel keys can be bound to (see `flowline.actions`).
M.actions = {
  'jump',
  'preview',
  'jump_call_site',
  'toggle',
  'expand',
  'collapse',
  'depth_increase',
  'depth_decrease',
  'switch_direction',
  'toggle_follow',
  'reroot',
  'refresh',
  'close',
  'help',
}

---@type flowline.Config
M.defaults = {
  direction = 'outgoing',
  depth = 2,
  max_depth = 8,
  max_nodes = 2000,
  max_concurrent_requests = 8,
  prefetch = true,
  follow = false,
  highlight_cursor = true,
  path_display = 'basename',
  panel = {
    position = 'right',
    width = 0.3,
    enter = true,
  },
  icons = {
    expanded = '▾',
    collapsed = '▸',
    leaf = '─',
    recursive = '↻',
    loading = '…',
    error = '!',
  },
  keymaps = {
    ['<CR>'] = 'jump',
    ['p'] = 'preview',
    ['c'] = 'jump_call_site',
    ['<Space>'] = 'toggle',
    ['l'] = 'expand',
    ['h'] = 'collapse',
    ['+'] = 'depth_increase',
    ['-'] = 'depth_decrease',
    ['t'] = 'switch_direction',
    ['f'] = 'toggle_follow',
    ['R'] = 'reroot',
    ['r'] = 'refresh',
    ['q'] = 'close',
    ['?'] = 'help',
  },
}

---@type flowline.Config
M.options = vim.deepcopy(M.defaults)

---Options as the user passed them to `setup()`, kept for `:checkhealth`.
---@type table
M.user_opts = {}

---@param ok boolean
---@param msg string
local function check(ok, msg)
  if not ok then
    error('flowline: invalid config: ' .. msg, 0)
  end
end

local function is_int(v)
  return type(v) == 'number' and math.floor(v) == v
end

local function is_pos_int(v)
  return is_int(v) and v > 0
end

local function one_of(v, list)
  return vim.tbl_contains(list, v)
end

---@param opts flowline.Config
local function validate(opts)
  check(one_of(opts.direction, { 'outgoing', 'incoming' }), "`direction` must be 'outgoing' or 'incoming'")
  check(is_pos_int(opts.max_depth), '`max_depth` must be a positive integer')
  check(is_pos_int(opts.depth) and opts.depth <= opts.max_depth, '`depth` must be an integer from 1 to `max_depth`')
  check(is_pos_int(opts.max_nodes), '`max_nodes` must be a positive integer')
  check(is_pos_int(opts.max_concurrent_requests), '`max_concurrent_requests` must be a positive integer')
  check(type(opts.prefetch) == 'boolean', '`prefetch` must be a boolean')
  check(type(opts.follow) == 'boolean', '`follow` must be a boolean')
  check(type(opts.highlight_cursor) == 'boolean', '`highlight_cursor` must be a boolean')
  check(one_of(opts.path_display, { 'basename', 'relative' }), "`path_display` must be 'basename' or 'relative'")

  check(type(opts.panel) == 'table', '`panel` must be a table')
  check(one_of(opts.panel.position, { 'right', 'left' }), "`panel.position` must be 'right' or 'left'")
  local w = opts.panel.width
  check(
    type(w) == 'number' and w > 0 and (w < 1 or is_int(w)),
    '`panel.width` must be a fraction between 0 and 1, or a positive integer'
  )
  check(type(opts.panel.enter) == 'boolean', '`panel.enter` must be a boolean')

  check(type(opts.icons) == 'table', '`icons` must be a table')
  for name in pairs(M.defaults.icons) do
    check(type(opts.icons[name]) == 'string', ('`icons.%s` must be a string'):format(name))
  end

  check(type(opts.keymaps) == 'table', '`keymaps` must be a table')
  for lhs, rhs in pairs(opts.keymaps) do
    check(type(lhs) == 'string', '`keymaps` keys must be strings')
    check(
      rhs == false or type(rhs) == 'function' or (type(rhs) == 'string' and one_of(rhs, M.actions)),
      ('`keymaps[%q]` must be false, a function, or one of: %s'):format(lhs, table.concat(M.actions, ', '))
    )
  end
end

---@param opts? table
function M.setup(opts)
  local merged = vim.tbl_deep_extend('force', vim.deepcopy(M.defaults), opts or {})
  validate(merged)
  M.options = merged
  M.user_opts = opts or {}
end

---Keys in `opts` that are not known options, as dotted paths. Used by `:checkhealth`.
---@param opts table
---@param defaults? table
---@param prefix? string
---@return string[]
function M.unknown_keys(opts, defaults, prefix)
  defaults = defaults or M.defaults
  local unknown = {}
  for k, v in pairs(opts) do
    local path = (prefix or '') .. tostring(k)
    if defaults[k] == nil then
      table.insert(unknown, path)
    elseif type(v) == 'table' and type(defaults[k]) == 'table' and k ~= 'keymaps' then
      vim.list_extend(unknown, M.unknown_keys(v, defaults[k], path .. '.'))
    end
  end
  table.sort(unknown)
  return unknown
end

return M
