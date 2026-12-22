-- Run with: nvim --clean --headless -l tests/run.lua
local root = vim.fs.dirname(vim.fs.dirname(vim.fs.normalize(debug.getinfo(1, 'S').source:sub(2))))
vim.opt.rtp:prepend(root)
package.path = root .. '/tests/?.lua;' .. package.path
vim.cmd('runtime plugin/flowline.lua')

local api = vim.api
local fake = require('fake_lsp')
local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp, 'p')
-- Real path: buffer names resolve symlinks (/var -> /private/var on macOS).
fake.root = vim.fs.normalize(assert(vim.uv.fs_realpath(tmp)))
fake.write_files()

vim.api.nvim_create_autocmd('BufReadPost', {
  pattern = fake.root .. '/*',
  callback = function(ev)
    vim.lsp.start({ name = 'fake', cmd = fake.cmd, root_dir = fake.root }, { bufnr = ev.buf })
  end,
})

local flowline = require('flowline')
local loader = require('flowline.loader')

local failures, count = 0, 0
local filter = _G.arg and _G.arg[1]

local function test(name, fn)
  if filter and not name:find(filter, 1, true) then
    return
  end
  count = count + 1
  -- Fresh state for every test.
  pcall(flowline.close)
  vim.cmd('silent! tabonly | silent! only | enew!')
  pcall(vim.cmd, 'silent! bwipeout! flowline://tree')
  flowline.session = nil
  loader.clear_cache()
  fake.reset()
  flowline.setup({})
  local ok, err = xpcall(fn, debug.traceback)
  if ok then
    io.write('ok   ', name, '\n')
  else
    failures = failures + 1
    io.write('FAIL ', name, '\n', tostring(err), '\n')
  end
end

local function eq(expected, actual, msg)
  if not vim.deep_equal(expected, actual) then
    error(('%sexpected %s, got %s'):format(msg and (msg .. ': ') or '', vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

local function wait_for(cond, msg)
  if not vim.wait(2000, cond, 5) then
    error('timed out waiting for ' .. msg, 2)
  end
end

---Waits until no request is queued or in flight, and the panel is rendered.
local function settle()
  wait_for(function()
    local s = flowline.session
    return not s or not loader.busy(s)
  end, 'requests to finish')
  vim.wait(20)
end

local function panel_win()
  for _, w in ipairs(api.nvim_list_wins()) do
    if vim.bo[api.nvim_win_get_buf(w)].filetype == 'flowline' then
      return w
    end
  end
end

local function count_panels()
  local n = 0
  for _, tab in ipairs(api.nvim_list_tabpages()) do
    for _, w in ipairs(api.nvim_tabpage_list_wins(tab)) do
      if vim.bo[api.nvim_win_get_buf(w)].filetype == 'flowline' then
        n = n + 1
      end
    end
  end
  return n
end

local function panel_lines()
  local w = panel_win()
  return w and api.nvim_buf_get_lines(api.nvim_win_get_buf(w), 0, -1, false) or {}
end

---Opens a fake file with the cursor on the function `name`.
local function edit(name)
  local f = fake.functions[name]
  if vim.bo.filetype == 'flowline' then
    vim.cmd('wincmd p')
  end
  vim.cmd('edit ' .. vim.fn.fnameescape(fake.root .. '/' .. f.file))
  fake.attach(api.nvim_get_current_buf())
  api.nvim_win_set_cursor(0, { f.line + 1, 9 })
  return api.nvim_get_current_win()
end

---Opens flowline on `name` and waits for the tree.
local function open(name, opts)
  local code = edit(name)
  flowline.open(opts)
  wait_for(function()
    return flowline.session ~= nil and flowline.session.roots[1].name == name
  end, 'the tree of ' .. name)
  settle()
  return code
end

---Moves the panel's cursor to the first line whose text contains `text`.
local function cursor_to(text)
  for i, line in ipairs(panel_lines()) do
    if line:find(text, 1, true) then
      api.nvim_win_set_cursor(panel_win(), { i, 0 })
      return
    end
  end
  error('no line with ' .. text)
end

---Highlight group of the name `name` on its first line in the panel.
local function name_group(name)
  local buf = api.nvim_win_get_buf(panel_win())
  for i, line in ipairs(panel_lines()) do
    local col = line:find(' ' .. name .. '  ', 1, true)
    if col then
      for _, m in ipairs(api.nvim_buf_get_extmarks(buf, -1, { i - 1, 0 }, { i - 1, -1 }, { details = true })) do
        if m[3] == col then
          return m[4].hl_group
        end
      end
    end
  end
  error('no line with ' .. name)
end

---Moves the cursor of the code window and lets flowline see it.
local function move_code_cursor(win, pos)
  api.nvim_set_current_win(win)
  api.nvim_win_set_cursor(win, pos)
  api.nvim_exec_autocmds('CursorMoved', {})
  vim.wait(20)
end

local function press(action)
  api.nvim_set_current_win(panel_win())
  require('flowline.actions')[action]()
  settle()
end

local OUT = 'callHierarchy/outgoingCalls'
local IN = 'callHierarchy/incomingCalls'

---------------------------------------------------------------------------
-- config

test('setup validates options', function()
  local ok, err = pcall(flowline.setup, { depth = 0 })
  eq(false, ok)
  assert(err:find('depth', 1, true), err)
  ok, err = pcall(flowline.setup, { keymaps = { x = 'nope' } })
  eq(false, ok)
  assert(err:find('keymaps', 1, true), err)
  ok = pcall(flowline.setup, { panel = { width = 0.3 }, keymaps = { q = false } })
  eq(true, ok)
end)

test('unknown_keys finds typos but allows any key in keymaps', function()
  local config = require('flowline.config')
  eq({ 'depht', 'panel.widht' }, config.unknown_keys({ depht = 1, panel = { widht = 1 }, keymaps = { x = 'jump' } }))
end)

---------------------------------------------------------------------------
-- tree and render (no LSP)

test('render draws guides, markers and file:line', function()
  open('main')
  eq({
    '▾ main  main.lua:1',
    '├─▾ auth  auth.lua:1',
    '│ ├── session  auth.lua:11',
    '│ └─▸ token  auth.lua:21',
    '├─▾ exec  exec.lua:1',
    '│ ├─▸ fetch  exec.lua:11',
    '│ └── respond  exec.lua:21',
    '└── log  log.lua:1',
  }, panel_lines())
end)

test('the winbar shows direction, depth and node count', function()
  open('main')
  local bar = vim.wo[panel_win()].winbar
  -- Prefetched nodes count too: the log under token and the query under fetch.
  eq(' Outgoing · depth 2 · 10 nodes', bar)
end)

test('a recursive call is marked and not expanded', function()
  open('a', {})
  flowline.set_depth(5)
  settle()
  eq({ '▾ a  cycle.lua:1', '└─▾ b  cycle.lua:11', '  └─↻ a  cycle.lua:1' }, panel_lines())
end)

test('max_nodes stops the tree and says how many calls are left out', function()
  flowline.setup({ max_nodes = 3 })
  open('main')
  eq({
    '▾ main  main.lua:1',
    '├─▾ auth  auth.lua:1',
    '│ └─… 2 more (max_nodes)',
    '├─▾ exec  exec.lua:1',
    '│ └─… 2 more (max_nodes)',
    '└─… 1 more (max_nodes)',
  }, panel_lines())
end)

---------------------------------------------------------------------------
-- loading, cache, depth

test('opening loads down to the configured depth', function()
  open('main')
  eq(1, fake.count('textDocument/prepareCallHierarchy'))
  -- main, then auth, exec and log; then, prefetched, session, token, fetch and respond.
  eq(8, fake.count(OUT))
end)

test('collapsing and expanding again sends no request', function()
  open('main')
  local before = fake.count(OUT)
  cursor_to('auth')
  press('toggle')
  eq('├─▸ auth  auth.lua:1', panel_lines()[2])
  press('toggle')
  eq('├─▾ auth  auth.lua:1', panel_lines()[2])
  eq(before, fake.count(OUT))
end)

test('+ loads only the new edge; - sends nothing; + again sends nothing', function()
  open('main')
  local before = fake.count(OUT)
  press('depth_increase')
  -- Only the query under fetch: depth 2 was prefetched, and the log under token is known
  -- (cached) to call nothing.
  eq(before + 1, fake.count(OUT))
  assert(vim.tbl_contains(panel_lines(), '│   └── log  log.lua:1'), vim.inspect(panel_lines()))
  local after = fake.count(OUT)
  press('depth_decrease')
  eq(after, fake.count(OUT))
  eq(8, #panel_lines())
  press('depth_increase')
  eq(after, fake.count(OUT))
end)

test('the same function elsewhere in the tree comes from the cache', function()
  open('main')
  flowline.set_depth(3)
  settle()
  local logs = 0
  for _, r in ipairs(fake.requests) do
    if r.method == OUT and r.name == 'log' then
      logs = logs + 1
    end
  end
  eq(1, logs)
end)

test('requests in flight stay under max_concurrent_requests', function()
  flowline.setup({ max_concurrent_requests = 2 })
  fake.hold = true
  edit('main')
  flowline.open()
  wait_for(function()
    return flowline.session ~= nil
  end, 'session')
  vim.wait(20)
  fake.release() -- main
  vim.wait(20)
  local s = flowline.session
  eq(2, s.inflight)
  eq(1, #s.queue)
  for _ = 1, 5 do
    fake.release()
    vim.wait(20)
  end
  settle()
  eq(8, fake.count(OUT))
end)

test('collapsed nodes are prefetched behind expansions, and shown as collapsed meanwhile', function()
  flowline.setup({ max_concurrent_requests = 1, depth = 1 })
  fake.hold = true
  edit('main')
  flowline.open()
  wait_for(function()
    return flowline.session ~= nil
  end, 'session')
  vim.wait(20)
  fake.release() -- main: auth, exec and log are prefetched, one at a time
  vim.wait(20)
  eq('auth', fake.requests[#fake.requests].name)
  eq('├─▸ auth  auth.lua:1', panel_lines()[2])
  cursor_to('log')
  api.nvim_set_current_win(panel_win())
  require('flowline.actions').expand()
  vim.wait(20)
  eq('└─… log  log.lua:1', panel_lines()[4])
  fake.release() -- auth
  vim.wait(20)
  eq('log', fake.requests[#fake.requests].name, 'log moved before exec')
  for _ = 1, 10 do
    fake.release()
    vim.wait(20)
  end
  settle()
end)

test('prefetch = false loads only what is expanded', function()
  flowline.setup({ prefetch = false })
  open('main')
  eq(4, fake.count(OUT))
  eq('│ ├─▸ session  auth.lua:11', panel_lines()[3])
end)

test('an error is shown on the node, and expanding again retries', function()
  fake.fail[OUT] = true
  edit('main')
  flowline.open()
  wait_for(function()
    return flowline.session ~= nil and flowline.session.roots[1].error ~= nil
  end, 'the error')
  settle()
  eq('! main  main.lua:1  fake failure', panel_lines()[1])
  fake.fail[OUT] = nil
  cursor_to('main')
  press('expand')
  eq('▾ main  main.lua:1', panel_lines()[1])
end)

test('answers for a replaced tree are dropped', function()
  fake.hold = true
  edit('main')
  flowline.open()
  wait_for(function()
    return flowline.session ~= nil
  end, 'session')
  local old = flowline.session
  fake.hold = false
  edit('exec')
  flowline.open()
  wait_for(function()
    return flowline.session ~= old
  end, 'new session')
  fake.release() -- the answer for main arrives late
  settle()
  eq(false, old.roots[1].loaded)
  eq('▾ exec  exec.lua:1', panel_lines()[1])
end)

test('refresh fetches again and keeps expanded nodes and the cursor', function()
  open('main')
  cursor_to('fetch')
  press('expand')
  local before = fake.count(OUT)
  press('refresh')
  assert(fake.count(OUT) > before, 'requests sent again')
  assert(vim.tbl_contains(panel_lines(), '│ │ └── query  db.lua:1'), vim.inspect(panel_lines()))
  local line = panel_lines()[api.nvim_win_get_cursor(panel_win())[1]]
  assert(line:find('fetch', 1, true), line)
end)

test('writing a file clears the cache', function()
  open('main')
  local before = fake.count(OUT)
  api.nvim_set_current_win(flowline.session.source_win)
  vim.cmd('silent write')
  press('reroot')
  assert(fake.count(OUT) > before, 'requests sent again')
end)

---------------------------------------------------------------------------
-- directions, reroot

test('incoming calls', function()
  open('log', { direction = 'incoming' })
  eq({
    '▾ log  log.lua:1',
    '├─▾ token  auth.lua:21',
    '│ └─▸ auth  auth.lua:1',
    '└── main  main.lua:1',
  }, panel_lines())
  eq(0, fake.count(OUT))
end)

test('t switches direction for the same root', function()
  open('token')
  press('switch_direction')
  eq('incoming', flowline.session.direction)
  eq('▾ token  auth.lua:21', panel_lines()[1])
  eq('└─▾ auth  auth.lua:1', panel_lines()[2])
end)

test('R makes the node the root; going back uses the cache', function()
  open('main')
  cursor_to('exec')
  press('reroot')
  eq('▾ exec  exec.lua:1', panel_lines()[1])
  local before = fake.count(OUT)
  edit('main')
  flowline.open()
  settle()
  eq('▾ main  main.lua:1', panel_lines()[1])
  -- Every call is cached.
  eq(before, fake.count(OUT))
end)

---------------------------------------------------------------------------
-- navigation

test('<CR> jumps to the definition in the code window and keeps the panel', function()
  local code = open('main')
  cursor_to('fetch')
  press('jump')
  eq(code, api.nvim_get_current_win())
  eq(fake.root .. '/exec.lua', vim.fs.normalize(api.nvim_buf_get_name(0)))
  eq({ 11, 9 }, api.nvim_win_get_cursor(0))
  assert(panel_win(), 'panel stays')
  flowline.focus()
  eq(panel_win(), api.nvim_get_current_win())
  local line = panel_lines()[api.nvim_win_get_cursor(0)[1]]
  assert(line:find('fetch', 1, true), 'cursor kept: ' .. line)
end)

test('p previews and keeps the cursor in the panel', function()
  local code = open('main')
  cursor_to('session')
  press('preview')
  eq(panel_win(), api.nvim_get_current_win())
  eq({ 11, 9 }, api.nvim_win_get_cursor(code))
end)

test('c jumps to the call site (outgoing: in the caller)', function()
  local code = open('main')
  cursor_to('exec')
  press('jump_call_site')
  eq(code, api.nvim_get_current_win())
  eq(fake.root .. '/main.lua', vim.fs.normalize(api.nvim_buf_get_name(0)))
  eq(2, api.nvim_win_get_cursor(0)[1])
end)

test('a jump opens a window when the panel is alone', function()
  open('main')
  api.nvim_set_current_win(panel_win())
  cursor_to('auth')
  -- Close the code window without releasing the panel.
  local code = flowline.session.source_win
  vim.cmd('noautocmd call nvim_win_close(' .. code .. ', v:true)')
  press('jump')
  eq(2, #api.nvim_list_wins())
  eq(fake.root .. '/auth.lua', vim.fs.normalize(api.nvim_buf_get_name(0)))
end)

---------------------------------------------------------------------------
-- follow

test('follow marks a function already in the tree without re-rooting', function()
  flowline.setup({ follow = true })
  local code = open('main')
  cursor_to('fetch')
  press('jump')
  eq(code, api.nvim_get_current_win())
  flowline.follow_cursor()
  vim.wait(50)
  eq('main', flowline.session.roots[1].name)
  eq('fetch', require('flowline.panel').node_at_cursor().name)
  eq('FlowlineCurrent', name_group('fetch'))
end)

test('follow reveals a node in a collapsed subtree', function()
  flowline.setup({ follow = true })
  open('main')
  cursor_to('auth')
  press('toggle')
  edit('session')
  flowline.follow_cursor()
  vim.wait(50)
  eq('main', flowline.session.roots[1].name)
  eq('session', require('flowline.panel').node_at_cursor().name)
end)

test('follow re-roots on a function outside the tree, keeping the focus', function()
  flowline.setup({ follow = true })
  open('main')
  local code = edit('a')
  flowline.follow_cursor()
  wait_for(function()
    return flowline.session.roots[1].name == 'a'
  end, 'new root')
  eq(code, api.nvim_get_current_win())
  eq(true, flowline.session.current == flowline.session.roots[1])
end)

test('follow sends no request while the cursor stays in one function', function()
  flowline.setup({ follow = true })
  open('main')
  edit('a')
  flowline.follow_cursor()
  settle()
  local before = fake.count('textDocument/prepareCallHierarchy')
  api.nvim_win_set_cursor(0, { 2, 0 })
  flowline.follow_cursor()
  vim.wait(30)
  eq(before, fake.count('textDocument/prepareCallHierarchy'))
end)

test('follow selects the call on the cursor line in a body, without a request', function()
  flowline.setup({ follow = true })
  local code = open('main')
  local before = fake.count('textDocument/prepareCallHierarchy')
  move_code_cursor(code, { 2, 0 })
  flowline.follow_cursor()
  vim.wait(30)
  eq(before, fake.count('textDocument/prepareCallHierarchy'))
  eq('auth', require('flowline.panel').node_at_cursor().name)
  eq(code, api.nvim_get_current_win())
end)

test('follow is off by default and f toggles it', function()
  open('main')
  edit('a')
  flowline.follow_cursor()
  vim.wait(30)
  eq('main', flowline.session.roots[1].name)
  press('toggle_follow')
  eq(true, flowline.following())
  assert(vim.wo[panel_win()].winbar:find('follow', 1, true))
end)

---------------------------------------------------------------------------
-- cursor highlights

test('the function the cursor is in, and the calls on its line, are highlighted', function()
  local code = open('main')
  move_code_cursor(code, { 2, 0 })
  eq('FlowlineCurrent', name_group('main'))
  eq('FlowlineCallSite', name_group('auth'))
  eq('FlowlineCallSite', name_group('exec'))
  eq('FlowlineCallSite', name_group('log'))
  eq('FlowlineName', name_group('session'))
  move_code_cursor(code, { 1, 0 })
  eq('FlowlineCurrent', name_group('main'))
  eq('FlowlineName', name_group('auth'))
end)

test('a function inside a collapsed node highlights the collapsed node', function()
  open('main')
  cursor_to('auth')
  press('toggle')
  local code = edit('session')
  move_code_cursor(code, { 12, 0 })
  eq('FlowlineNear', name_group('auth'))
  cursor_to('auth')
  press('toggle')
  eq('FlowlineCurrent', name_group('session'))
end)

test('incoming: the caller is current, the function it calls on the line is the call', function()
  local code = open('log', { direction = 'incoming' })
  api.nvim_set_current_win(code)
  edit('main')
  move_code_cursor(api.nvim_get_current_win(), { 2, 0 })
  eq('FlowlineCurrent', name_group('main'))
  eq('FlowlineCallSite', name_group('log'))
end)

test('the function around the cursor comes from document symbols when items cover only the name', function()
  fake.short_ranges = true
  local code = open('main')
  move_code_cursor(code, { 1, 0 }) -- fetch the symbols
  vim.wait(50)
  move_code_cursor(code, { 2, 0 })
  eq('FlowlineCurrent', name_group('main'))
  edit('exec')
  move_code_cursor(api.nvim_get_current_win(), { 2, 0 })
  vim.wait(50)
  eq('FlowlineCurrent', name_group('exec'))
  eq('FlowlineCallSite', name_group('fetch'))
end)

test('without document symbols, the ranges of the items are used', function()
  fake.symbols = false
  local code = open('main')
  move_code_cursor(code, { 3, 0 })
  vim.wait(50)
  eq('FlowlineCurrent', name_group('main'))
end)

test('highlight_cursor = false turns the highlights off', function()
  flowline.setup({ highlight_cursor = false })
  local code = open('main')
  move_code_cursor(code, { 2, 0 })
  eq('FlowlineRoot', name_group('main'))
  eq('FlowlineName', name_group('auth'))
end)

test('the cursor in the panel keeps the highlights of the code position', function()
  local code = open('main')
  move_code_cursor(code, { 2, 0 })
  api.nvim_set_current_win(panel_win())
  api.nvim_exec_autocmds('CursorMoved', {})
  vim.wait(20)
  eq('FlowlineCallSite', name_group('auth'))
end)

---------------------------------------------------------------------------
-- panel lifecycle

test('the panel is 30% of the screen by default', function()
  open('main')
  eq(math.floor(vim.o.columns * 0.3 + 0.5), api.nvim_win_get_width(panel_win()))
end)

test('the panel opens on the right with the configured width', function()
  flowline.setup({ panel = { width = 33 } })
  local code = open('main')
  local w = panel_win()
  eq(33, api.nvim_win_get_width(w))
  assert(api.nvim_win_get_position(w)[2] > api.nvim_win_get_position(code)[2], 'right of the code')
  eq(true, vim.wo[w].winfixbuf)
  eq(w, api.nvim_get_current_win())
end)

test('panel.enter = false keeps the cursor in the code', function()
  flowline.setup({ panel = { enter = false } })
  local code = open('main')
  eq(code, api.nvim_get_current_win())
end)

test('q closes the panel; toggle reopens it with the same tree', function()
  open('main')
  press('close')
  eq(nil, panel_win())
  flowline.toggle()
  eq('▾ main  main.lua:1', panel_lines()[1])
  flowline.toggle()
  eq(nil, panel_win())
end)

test('closing the code window does not leave the panel alone', function()
  open('main')
  api.nvim_set_current_win(flowline.session.source_win)
  vim.cmd('close')
  vim.wait(50)
  eq(1, #api.nvim_list_wins())
  eq(0, count_panels())
  eq(false, vim.wo.winfixbuf)
  eq('', vim.wo.winbar)
end)

test(':only in the panel leaves an ordinary window', function()
  open('main')
  api.nvim_set_current_win(panel_win())
  vim.cmd('only')
  vim.wait(50)
  eq(0, count_panels())
  vim.cmd('enew') -- no E1513 (winfixbuf)
end)

test(':q in the last code window closes the panel first', function()
  open('main')
  api.nvim_set_current_win(flowline.session.source_win)
  api.nvim_exec_autocmds('QuitPre', {})
  eq(0, count_panels())
  eq(1, #api.nvim_list_wins())
end)

test('the panel moves to the tab page it is opened in', function()
  open('main')
  vim.cmd('tabnew')
  flowline.toggle()
  eq(1, count_panels())
  assert(panel_win() and api.nvim_win_get_tabpage(panel_win()) == api.nvim_get_current_tabpage())
end)

test(':Flowline without a language server warns', function()
  local msgs = {}
  local orig = vim.notify
  vim.notify = function(m)
    table.insert(msgs, m)
  end
  vim.cmd('enew')
  vim.cmd('Flowline')
  vim.notify = orig
  assert(msgs[1] and msgs[1]:find('no language server', 1, true), vim.inspect(msgs))
end)

test('the filetype is set last so users can override buffer options', function()
  local seen
  api.nvim_create_autocmd('FileType', {
    pattern = 'flowline',
    once = true,
    callback = function(ev)
      seen = vim.fn.maparg('q', 'n', false, true).buffer == 1 and vim.bo[ev.buf].buftype
    end,
  })
  open('main')
  eq('nofile', seen)
end)

test(':checkhealth flowline runs', function()
  vim.cmd('checkhealth flowline')
  local buf = api.nvim_get_current_buf()
  wait_for(function()
    return table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), '\n'):find('Configuration is valid', 1, true) ~= nil
  end, 'the health report')
end)

io.write(('\n%d tests, %d failures\n'):format(count, failures))
for _, c in ipairs(vim.lsp.get_clients()) do
  c:stop(true)
end
vim.fn.delete(fake.root, 'rf')
os.exit(failures == 0 and 0 or 1)
