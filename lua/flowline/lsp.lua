---LSP call hierarchy requests.
local M = {}

M.PREPARE = 'textDocument/prepareCallHierarchy'

---@type table<flowline.Direction, string>
M.methods = {
  outgoing = 'callHierarchy/outgoingCalls',
  incoming = 'callHierarchy/incomingCalls',
}

---A call, the same shape for both directions.
---@class flowline.Call
---@field item lsp.CallHierarchyItem The callee (outgoing) or the caller (incoming).
---@field ranges lsp.Range[] `fromRanges` of the call.

---Clients attached to `bufnr` that support call hierarchy.
---@param bufnr integer
---@return vim.lsp.Client[]
function M.clients(bufnr)
  return vim.lsp.get_clients({ bufnr = bufnr, method = M.PREPARE })
end

---@param err any
---@return string
local function err_text(err)
  if type(err) == 'table' and err.message then
    return err.message
  end
  return tostring(err)
end

---Sends a request; calls `cb` exactly once, possibly synchronously.
---@param client vim.lsp.Client
---@param method string
---@param params table
---@param bufnr? integer
---@param cb fun(err?: string, result?: any)
---@return integer? request_id
local function request(client, method, params, bufnr, cb)
  if bufnr and not vim.api.nvim_buf_is_valid(bufnr) then
    bufnr = nil
  end
  local ok, id = client:request(method, params, function(err, result)
    if err then
      cb(err_text(err))
    else
      cb(nil, result)
    end
  end, bufnr)
  if not ok then
    cb(('%s: request failed'):format(client.name))
    return nil
  end
  return id
end

---`textDocument/prepareCallHierarchy` at the cursor of `win`.
---@param client vim.lsp.Client
---@param win integer
---@param cb fun(err?: string, items?: lsp.CallHierarchyItem[])
---@return integer? request_id
function M.prepare(client, win, cb)
  local bufnr = vim.api.nvim_win_get_buf(win)
  local params = vim.lsp.util.make_position_params(win, client.offset_encoding)
  return request(client, M.PREPARE, params, bufnr, function(err, result)
    cb(err, not err and (result or {}) or nil)
  end)
end

---Incoming or outgoing calls of `item`.
---@param client vim.lsp.Client
---@param direction flowline.Direction
---@param item lsp.CallHierarchyItem
---@param bufnr? integer Buffer the request is made for (only for `LspRequest` events).
---@param cb fun(err?: string, calls?: flowline.Call[])
---@return integer? request_id
function M.calls(client, direction, item, bufnr, cb)
  return request(client, M.methods[direction], { item = item }, bufnr, function(err, result)
    if err then
      return cb(err)
    end
    local calls = {}
    for _, c in ipairs(result or {}) do
      local target = direction == 'outgoing' and c.to or c.from
      if target then
        table.insert(calls, { item = target, ranges = c.fromRanges or {} })
      end
    end
    cb(nil, calls)
  end)
end

M.SYMBOLS = 'textDocument/documentSymbol'

---Function, Method, Constructor.
local FUNCTION_KINDS = { [6] = true, [9] = true, [12] = true }

---Where a function is in a file, from `textDocument/documentSymbol`.
---@class flowline.Symbol
---@field name string
---@field first integer First line of the whole function (0-based).
---@field last integer Last line of the whole function.
---@field line integer Line of its name.

---Functions of a buffer, with their whole ranges. Call hierarchy items may only cover the
---name (clangd does so for calls), so these say which function the cursor is in.
---@param client vim.lsp.Client
---@param bufnr integer
---@param cb fun(err?: string, symbols?: flowline.Symbol[])
---@return integer? request_id
function M.symbols(client, bufnr, cb)
  local params = { textDocument = vim.lsp.util.make_text_document_params(bufnr) }
  return request(client, M.SYMBOLS, params, bufnr, function(err, result)
    if err then
      return cb(err)
    end
    local out = {} ---@type flowline.Symbol[]
    local function visit(list)
      for _, sym in ipairs(list or {}) do
        -- DocumentSymbol has range + selectionRange; SymbolInformation has location.range.
        local range = sym.range or (sym.location and sym.location.range)
        if range and FUNCTION_KINDS[sym.kind] then
          table.insert(out, {
            name = sym.name,
            first = range.start.line,
            last = range['end'].line,
            line = (sym.selectionRange or range).start.line,
          })
        end
        visit(sym.children)
      end
    end
    visit(result)
    cb(nil, out)
  end)
end

---@param client_id integer
---@param id integer
function M.cancel(client_id, id)
  local client = vim.lsp.get_client_by_id(client_id)
  if client then
    pcall(client.cancel_request, client, id)
  end
end

return M
