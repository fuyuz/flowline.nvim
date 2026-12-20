---An in-process language server that answers call hierarchy requests from a fixed graph.
local M = {}

---Functions of the fake project: name -> { file, line (0-based), calls = { name, ... } }.
---`main` calls `auth`, `exec`, `log`; `a` and `b` call each other.
M.functions = {
  main = { file = 'main.lua', line = 0, calls = { 'auth', 'exec', 'log' } },
  auth = { file = 'auth.lua', line = 0, calls = { 'session', 'token' } },
  session = { file = 'auth.lua', line = 10, calls = {} },
  token = { file = 'auth.lua', line = 20, calls = { 'log' } },
  exec = { file = 'exec.lua', line = 0, calls = { 'fetch', 'respond' } },
  fetch = { file = 'exec.lua', line = 10, calls = { 'query' } },
  query = { file = 'db.lua', line = 0, calls = {} },
  respond = { file = 'exec.lua', line = 20, calls = {} },
  log = { file = 'log.lua', line = 0, calls = {} },
  a = { file = 'cycle.lua', line = 0, calls = { 'b' } },
  b = { file = 'cycle.lua', line = 10, calls = { 'a' } },
}

---@type string Directory the fake files live in.
M.root = ''

---Requests received: list of { method, name }.
M.requests = {}

---Methods that answer with an error.
M.fail = {}

---When true, call hierarchy items cover only the line of the name, like clangd's.
M.short_ranges = false

---When false, the server does not answer textDocument/documentSymbol.
M.symbols = true

---When true, call hierarchy responses wait until `M.release()`.
M.hold = false
local held = {}

function M.release()
  local h = held
  held = {}
  for _, fn in ipairs(h) do
    fn()
  end
end

function M.reset()
  M.short_ranges = false
  M.symbols = true
  M.requests = {}
  M.fail = {}
  M.hold = false
  held = {}
end

---@param method string
---@return integer
function M.count(method)
  local n = 0
  for _, r in ipairs(M.requests) do
    if r.method == method then
      n = n + 1
    end
  end
  return n
end

function M.uri(file)
  return vim.uri_from_fname(M.root .. '/' .. file)
end

local function item(name)
  local f = M.functions[name]
  local name_range = {
    start = { line = f.line, character = 9 },
    ['end'] = { line = f.line, character = 9 + #name },
  }
  local last = M.short_ranges and f.line or f.line + 2
  return {
    name = name,
    kind = 12,
    uri = M.uri(f.file),
    range = { start = { line = f.line, character = 0 }, ['end'] = { line = last, character = 3 } },
    selectionRange = name_range,
    data = { name = name },
  }
end

---Function at a position: on its line range, or on a line `-- call <name>`.
local function at(uri, line)
  for name, f in pairs(M.functions) do
    if M.uri(f.file) == uri and line >= f.line and line <= f.line + 2 then
      return name
    end
  end
end

---Writes the fake files: each function is `function <name>()` on its line.
function M.write_files()
  local files = {}
  for name, f in pairs(M.functions) do
    files[f.file] = files[f.file] or {}
    local lines = files[f.file]
    for i = #lines + 1, f.line + 3 do
      lines[i] = ''
    end
    lines[f.line + 1] = 'function ' .. name .. '()'
    local body = {}
    for _, c in ipairs(f.calls) do
      table.insert(body, c .. '()')
    end
    lines[f.line + 2] = '  ' .. table.concat(body, '; ')
    lines[f.line + 3] = 'end'
  end
  for file, lines in pairs(files) do
    vim.fn.writefile(lines, M.root .. '/' .. file)
  end
end

local function outgoing(name)
  local out = {}
  local f = M.functions[name]
  for i, c in ipairs(f.calls) do
    local col = 2 + (i - 1) * 4
    table.insert(out, {
      to = item(c),
      fromRanges = {
        { start = { line = f.line + 1, character = col }, ['end'] = { line = f.line + 1, character = col + #c } },
      },
    })
  end
  return out
end

local function incoming(name)
  local out = {}
  for caller, f in pairs(M.functions) do
    for _, c in ipairs(f.calls) do
      if c == name then
        table.insert(out, {
          from = item(caller),
          fromRanges = {
            { start = { line = f.line + 1, character = 2 }, ['end'] = { line = f.line + 1, character = 3 } },
          },
        })
      end
    end
  end
  return out
end

local handlers = {
  initialize = function()
    return { capabilities = { callHierarchyProvider = true, documentSymbolProvider = true } }
  end,
  ['textDocument/documentSymbol'] = function(params)
    if not M.symbols then
      return {}
    end
    local out = {}
    for name, f in pairs(M.functions) do
      if M.uri(f.file) == params.textDocument.uri then
        table.insert(out, {
          name = name,
          kind = 12,
          range = { start = { line = f.line, character = 0 }, ['end'] = { line = f.line + 2, character = 3 } },
          selectionRange = {
            start = { line = f.line, character = 9 },
            ['end'] = { line = f.line, character = 9 + #name },
          },
        })
      end
    end
    return out
  end,
  shutdown = function()
    return nil
  end,
  ['textDocument/prepareCallHierarchy'] = function(params)
    local name = at(params.textDocument.uri, params.position.line)
    return name and { item(name) } or {}, name
  end,
  ['callHierarchy/outgoingCalls'] = function(params)
    return outgoing(params.item.data.name), params.item.data.name
  end,
  ['callHierarchy/incomingCalls'] = function(params)
    return incoming(params.item.data.name), params.item.data.name
  end,
}

---`cmd` for vim.lsp.start().
function M.cmd(dispatchers)
  local closing = false
  local next_id = 0
  return {
    request = function(method, params, callback, notify_reply_callback)
      next_id = next_id + 1
      local id = next_id
      local handler = handlers[method]
      local result, name
      if handler then
        result, name = handler(params)
      end
      if method ~= 'initialize' and method ~= 'shutdown' then
        table.insert(M.requests, { method = method, name = name })
      end
      local function respond()
        if M.fail[method] then
          callback({ code = -32603, message = 'fake failure' }, nil)
        else
          callback(nil, result)
        end
        if notify_reply_callback then
          notify_reply_callback(id)
        end
      end
      local is_call = method:find('^callHierarchy/') ~= nil
      vim.schedule(function()
        if M.hold and is_call then
          table.insert(held, respond)
        else
          respond()
        end
      end)
      return true, id
    end,
    notify = function(method)
      if method == 'exit' then
        dispatchers.on_exit(0, 15)
      end
      return true
    end,
    is_closing = function()
      return closing
    end,
    terminate = function()
      closing = true
    end,
  }
end

---Starts the server for `bufnr` and waits until it is attached.
---@param bufnr integer
---@return integer client_id
function M.attach(bufnr)
  local id = vim.lsp.start({ name = 'fake', cmd = M.cmd, root_dir = M.root }, { bufnr = bufnr })
  assert(id, 'fake server did not start')
  vim.wait(1000, function()
    local c = vim.lsp.get_client_by_id(id)
    return c ~= nil and c.initialized == true
  end, 5)
  return id
end

return M
