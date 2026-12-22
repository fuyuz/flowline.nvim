# flowline.nvim — Design

This document describes how flowline.nvim is built. The user-facing behaviour is in
[README.md](../README.md); this file covers the structure behind it and the decisions
that shape it.

It follows the official guidance in `:help lua-plugin` and the conventions of
[opencode-peek.nvim](https://github.com/fuyuz/opencode-peek.nvim).

## 1. Principles

| Guidance (`:help lua-plugin`)                     | What flowline does                                                                 |
| ------------------------------------------------- | ---------------------------------------------------------------------------------- |
| Keep `plugin/<name>.lua` small, defer `require()` | `plugin/flowline.lua` defines `:Flowline` and `<Plug>` maps only; each `require`s on use |
| Avoid creating global keymaps                     | No global keymaps. `<Plug>` mappings, a command and a Lua API. Panel keys are buffer-local |
| `setup()` only configures                         | `setup()` merges and validates options. Everything works without calling it      |
| Validate config, report unknown keys in health    | `setup()` checks every option and raises on the first error; unknown keys reported by `:checkhealth flowline` |
| Set the plugin buffer's filetype as late as possible | `filetype=flowline` is set after options and keymaps, so `ftplugin/flowline.lua` can override them |
| LuaCATS annotations, LuaLS in CI                  | All modules annotated; `.luarc.json` checked in                                    |
| vimdoc                                            | `doc/flowline.txt`                                                                 |
| SemVer releases                                   | Tags `vX.Y.Z`                                                                      |

Minimum Neovim: **0.11** (`client:request()` method syntax, `vim.str_byteindex()` with an encoding,
`nvim_open_win()` with `split`, `winfixbuf`). Functions renamed in later versions
(`vim.uri_to_fname()` -> `vim.uri.to_fname()`, …) go through `lua/flowline/compat.lua`.

## 2. Layout

```text
plugin/flowline.lua       :Flowline command, <Plug> mappings. No eager require
lua/flowline/
  init.lua                Public API (setup/open/close/toggle/focus/refresh); owns the session
  config.lua              Defaults, merge, validation, unknown_keys() for health
  lsp.lua                 Client choice, prepare / incoming / outgoing requests, cancel
  tree.lua                Node model and tree operations. Pure: no LSP, no UI
  loader.lua              Cache, request queue, generation check: LSP results -> tree nodes
  locate.lua              Nodes at a cursor position (function around it, calls on its line). Pure
  render.lua              Tree -> lines + highlights + line->node map. Pure
  panel.lua               Panel window/buffer lifecycle, autocmds, winbar
  actions.lua             Functions bound to panel keys
  highlights.lua          Highlight groups (default links)
  compat.lua              Functions renamed after Neovim 0.11
  health.lua              :checkhealth flowline
doc/flowline.txt
tests/run.lua             Test runner: nvim --clean --headless -l tests/run.lua
tests/fake_lsp.lua        In-process fake language server
scripts/typecheck.lua     LuaLS check with Neovim's runtime as a library
Makefile                  make test / make lint / make typecheck / make doc
```

Dependency direction (no cycles):

```text
plugin/ ──> init ──> actions ──> loader ──> lsp
                 │          └──> tree
                 └──> panel ──> render ──> tree
config, highlights: used by any module
```

`tree` and `render` have no side effects, so most of the logic is testable without a
language server or a window.

## 3. Data model

### 3.1 Node

```lua
---@class flowline.Node
---@field id integer                    Unique within the session; used to keep the cursor on a node across renders
---@field key string                    Identity of the function: "<uri>#<line>:<character>" of selectionRange.start
---@field item lsp.CallHierarchyItem    As returned by the server. Sent back unchanged (it may carry `data`)
---@field name string
---@field detail? string
---@field kind lsp.SymbolKind
---@field uri string
---@field range lsp.Range
---@field selectionRange lsp.Range
---@field call_uri? string              File of call_ranges (see 3.3). nil for roots
---@field call_ranges lsp.Range[]       `fromRanges` of the call that led here
---@field depth integer                 0 for roots
---@field loaded boolean                Children have been fetched (or taken from the cache)
---@field expanded boolean              Children are visible
---@field loading boolean               A request for the children is in flight
---@field recursive boolean             `key` already appears among the ancestors; never expanded
---@field error? string                 The last request failed
---@field omitted integer               Children dropped because of max_nodes
---@field children flowline.Node[]
---@field parent? flowline.Node
```

`loaded` and `expanded` are independent, as the spec requires: collapsing keeps
`children`, and expanding a loaded node never sends a request.

### 3.2 Session

One session holds one tree. Opening flowline on another function replaces the session.

```lua
---@class flowline.Session
---@field direction 'outgoing'|'incoming'
---@field client_id integer             All requests go to the client that answered prepare
---@field position_encoding string      The client's offset encoding, for jumping
---@field roots flowline.Node[]         prepareCallHierarchy may return several items
---@field depth integer                 Global depth (levels shown below the roots)
---@field node_count integer
---@field generation integer            Bumped on refresh/replace; stale responses are dropped
---@field source_win integer            Window flowline was opened from; jump target
---@field current? flowline.Node        Found by follow with a request, when the cursor is in no node (7.1)
```

`flowline.Call = { item = lsp.CallHierarchyItem, ranges = lsp.Range[] }`, normalized from
`CallHierarchyOutgoingCall { to, fromRanges }` and `CallHierarchyIncomingCall { from, fromRanges }`.

### 3.3 Call sites

`fromRanges` means different things in each direction:

| Direction | Child item                 | `fromRanges` are in   | So `call_uri` is |
| --------- | -------------------------- | --------------------- | ---------------- |
| outgoing  | the callee (`to`)          | the parent (caller)   | `parent.uri`     |
| incoming  | the caller (`from`)        | the child (caller)    | `child.uri`      |

`c` (jump to call site) uses `call_uri` + `call_ranges[1]`.

## 4. Loading

### 4.1 Opening

1. `lsp.clients(bufnr)` = `vim.lsp.get_clients({ bufnr, method = 'textDocument/prepareCallHierarchy' })`.
   None: warn "No language server with call hierarchy support". Several: use the first
   (an option to choose may come later).
2. `textDocument/prepareCallHierarchy` with `vim.lsp.util.make_position_params(0, client.offset_encoding)`.
   Empty result: warn "No function under the cursor".
3. Create the session, one root per item, open/reuse the panel, then `set_depth(config.depth)`.

### 4.2 Children: `loader.load(session, node, on_done)`

```text
node.loaded or node.recursive  -> on_done() now
cache hit                      -> tree.add_children(node, calls); on_done() now
otherwise                      -> node.loading = true; queue the request
```

- **Queue**: at most `max_concurrent_requests` requests in flight; the rest wait in FIFO order.
- **Prefetch** (`prefetch`, default `true`): when a node's children are shown (by the depth,
  `expand`, `restore` or a reveal), its collapsed children are loaded too, through a second queue
  (`prefetch_queue`) that is served only when the main queue is empty. Loading a node that waits
  there moves it to the front of the main queue. So every collapsed node on screen shows `▸`
  or `─` correctly before it is expanded, and expanding one usually needs no request. A
  collapsed node being prefetched is drawn as collapsed, not as loading. Prefetched nodes count
  toward `max_nodes`.
- **Generation**: each request remembers `session.generation`. A response for an older
  generation, or for a replaced session, is dropped.
- **Cancel**: replacing or refreshing the session cancels in-flight requests with
  `client:cancel_request(id)` and clears the queue.
- **Errors**: `node.error` is set and shown on the line; `node.loaded` stays false, so
  expanding it again retries.
- **Coalesced render**: every state change calls `panel.request_render()`, which renders
  once per event-loop tick (`vim.schedule` with a pending flag).

### 4.3 `tree.add_children(node, calls)`

For each call, in the server's order (sorted by file then line, so the order is stable):

- Build a child with `depth = node.depth + 1`.
- **Recursion**: walk up the parents; if one has the same `key`, set `recursive = true`,
  `loaded = true`, no children. Only ancestors count: the same function in two branches is
  fine, and the second one is served by the cache.
- **max_nodes**: when `session.node_count` would exceed it, stop and set `node.omitted` to
  the number of calls left out. Rendered as `… N more (max_nodes)`.

### 4.4 Cache

`cache[client_id]["<direction>|<node.key>"] = flowline.Call[]`, kept in `loader`.

- It belongs to the client, not to the session, so a new root (from `:Flowline`, `R` or
  follow) reuses everything already fetched. Going back to an earlier root sends almost
  no requests.
- Collapsing, `-`, `+` back, and the same function appearing elsewhere in the tree never
  re-request.
- Cleared for a client on `r` (refresh), on `BufWritePost` of a buffer attached to it (call
  relations may have changed; the tree on screen is kept until `r`), and on `LspDetach`
  when it leaves its last buffer.

## 5. Depth control

`session.depth = D` means: every node with `depth < D` is expanded.

- `set_depth(D)` (clamped to `1..max_depth`) walks the tree:
  - `node.depth < D`: `expanded = true`; if not loaded, `loader.load()` and continue into the
    children when they arrive.
  - `node.depth >= D`: `expanded = false`. Children stay loaded.
- `+` = `set_depth(D + 1)`: the new edge was prefetched, so only its collapsed children are
  requested (prefetch).
- `-` = `set_depth(D - 1)`: no requests at all.
- Expanding or collapsing a single node (`<Space>`, `l`, `h`) changes only that node's
  `expanded` flag and loads it if needed. The next `+` / `-` resets all flags to match the
  new depth, so the result of `+` / `-` is always predictable.

## 6. Panel

### 6.1 Window

- Opened with `nvim_open_win(buf, enter, { split = 'right' | 'left', win = -1, width = … })`:
  a full-height split at the edge of the screen.
- Window options: `winfixwidth`, `winfixbuf`, `nonumber`, `norelativenumber`, `signcolumn=no`,
  `foldcolumn=0`, `statuscolumn=`, `nowrap`, `nolist`, `nospell`, `cursorline`.
- Buffer: `buftype=nofile`, `bufhidden=hide`, `noswapfile`, `nomodifiable` (made modifiable only
  while rendering), name `flowline://tree` (fixed: renaming a buffer leaves an alternate-file
  buffer behind). `filetype=flowline` is set last.
- The width is set again after `winfixwidth`, since `equalalways` may even it out on open. A
  width the user resizes the panel to is kept until the next `setup()`.
- **winbar**: ` Outgoing · depth 2 · 34 nodes` plus `· loading` while requests are in flight.
  Keeps every buffer line a node, so line -> node needs no offset.
- One panel, in one tab page. Opening flowline in another tab page moves it there.

### 6.2 Lifecycle (same cases opencode-peek handles)

| Situation                                      | Behaviour                                                       |
| ---------------------------------------------- | --------------------------------------------------------------- |
| `q`, `:Flowline close`, `:q` in the panel      | Panel window closes; the session and the buffer are kept       |
| `:q` in the last code window (`QuitPre`)       | Panel closes first, so Neovim does not stay open with only the panel |
| The panel becomes the last window (`:only` in it, `WinClosed` of the others) | Release it: turn off `winfixbuf`/`winfixwidth`, clear winbar, put an empty buffer in it |
| `:Flowline toggle` with a session but no panel | Reopen the panel with the same tree and cursor                 |

### 6.3 Rendering (`render.lua`)

Input: the session. Output: `{ lines, highlights, nodes }` where `nodes[lnum]` is the node
on that line. `panel` writes the lines, applies highlights as extmarks in one namespace,
and puts the cursor back on the node it was on before (by `id`), or on its nearest visible
ancestor if it was collapsed away.

```text
▾ main                    main.go:12
├─▾ authenticate          auth.go:30
│ ├── getSession          session.go:8
│ └─↻ authenticate        auth.go:30
├─▸ execute               exec.go:5
├─… fetchUser             user.go:20
└─! broken                x.go:1
```

- Guides from the ancestors: `│ ` if the ancestor has a next sibling, else `  `; then `├─` / `└─`.
- Marker: `▾` expanded, `▸` collapsed (not loaded, or has children), `─` leaf (loaded, no
  children), `↻` recursive, `…` loading, `!` error. All configurable in `icons`.
- A node that was never loaded is drawn as `▸` even if it calls nothing: that is only known
  after the request. Prefetch (4.2) loads every collapsed node on screen, so this lasts only
  until its answer arrives (or always, with `prefetch = false`). When the cache already knows
  the function calls nothing, the node is created as a loaded leaf and drawn as `─`.
- `file:line` follows the name. `path_display = 'basename'` (default) or `'relative'` (to cwd).

Highlight groups, all `default` links so colorschemes can override them:

| Group               | Default link        | Used for                  |
| ------------------- | ------------------- | ------------------------- |
| `FlowlineRoot`      | `Title`             | root names                |
| `FlowlineName`      | `Function`          | function names            |
| `FlowlineFile`      | `Comment`           | `file:line`               |
| `FlowlineGuide`     | `NonText`           | tree guides               |
| `FlowlineMarker`    | `Special`           | ▾ ▸                       |
| `FlowlineRecursive` | `DiagnosticWarn`    | ↻ and the name after it   |
| `FlowlineLoading`   | `Comment`           | …                         |
| `FlowlineError`     | `DiagnosticError`   | ! and the error text      |
| `FlowlineCurrent`   | `CursorLineNr`      | the function the cursor is in (7.2) |
| `FlowlineCallSite`  | `Search`            | functions called on the cursor line (7.2) |
| `FlowlineNear`      | `Underlined`        | collapsed node hiding a marked node (7.2) |

## 7. Navigation

- **Target window**: `session.source_win` if it is still valid and not the panel; otherwise
  the previous window (`wincmd p`) if it is not the panel; otherwise a new split beside the panel.
- **Jump** (`<CR>`): load the buffer, set it in the target window, and put the cursor on
  `selectionRange.start` (converted with `vim.str_byteindex()` and the client's encoding),
  adding to the jumplist. Not `vim.lsp.util.show_document()`: it pushes a tagstack entry with
  `expand('<cword>')`, which raises E348 when the target window has no word under the cursor.
  The panel keeps its tree and cursor, so `:Flowline focus` (or `<Plug>(flowline-focus)`)
  returns to the same place.
- **Preview** (`p`): same, then the focus goes back to the panel.
- **Call site** (`c`): jump to `call_uri` + `call_ranges[1]` (see 3.3).
- `source_win` is updated to the window the jump used.
- Switching files in the code window does not touch the panel: the tree changes only when
  a new root is chosen (`:Flowline`, `R`, or follow).

### 7.1 Follow

Option `follow` (default `false`), toggled in the panel with `f`.

Which function is "under the cursor" is up to the server: `prepareCallHierarchy` answers for the
callable at the position, which for many servers means the function name under the cursor
(in its definition or in a call), not the function whose body the cursor is in. Step 1's "range
of the last function" is only recorded when the answer is the function the cursor is inside. The winbar shows
`· follow` while it is on.

On `CursorHold` in a window other than the panel, while the panel is open in the current
tab page and follow is on:

0. **Local lookup first** (7.2): if the cursor is inside a function of the tree, select the call
   on the cursor line (shallowest), else that function; reveal it. No request.
1. Skip if the buffer has no client with call hierarchy support, or if the cursor is still
   inside the range of the last function found (no request while moving within one function).
2. `prepareCallHierarchy` at the cursor. Empty result (cursor outside any function): do nothing.
3. **The function is already in the tree** (a visible or loaded node with the same `key`;
   roots first, then the shallowest): mark it as `session.current`, expand its ancestors,
   and move the panel cursor to it. The root does not change. Jumping from the panel always
   lands here, so browsing the tree never replaces it.
4. **The function is not in the tree**: open it as the new root in the same direction, as
   `:Flowline` would. Expansion state of the old tree is lost; fetched calls are in the cache.

Requests are guarded by the generation counter like any other, so a slow answer for a
function the cursor has already left is dropped. The node found in step 3 is kept as
`session.current` (highlighted as `current`) until the cursor moves.

### 7.2 Cursor highlights

Option `highlight_cursor` (default `true`). On `CursorMoved` / `BufEnter` / `WinEnter` in a code
window, `init` records `{ buf, fname, line, symbols }`; the panel computes marks at every render
with `locate.marks()`:

| Mark      | Group              | Nodes                                                               |
| --------- | ------------------ | ------------------------------------------------------------------- |
| `current` | `FlowlineCurrent`  | every node of the innermost function around the cursor that is in the tree |
| `call`    | `FlowlineCallSite` | the function called on the cursor line: a node whose `call_ranges` (in `call_fname`) hold the line; outgoing: that node, incoming: its parent |
| `near`    | `FlowlineNear`     | the nearest visible ancestor of a marked node hidden in a collapsed subtree |

Precedence: `current` > `call` > `near`. The cursor in the panel keeps the last code position.
A render happens only when the marks change (compared as a sorted key string).

**Function ranges.** Call hierarchy items should carry the whole function in `range`, but servers
differ: clangd does so for `prepareCallHierarchy` only, and gives just the name's line for the
items of `outgoingCalls`. So the function around the cursor comes from
`textDocument/documentSymbol` (Function, Method, Constructor), matched to nodes by the line of the
name (and the name, when several nodes share the line). Symbols are fetched once per
`changedtick` of the buffer and dropped on `BufWipeout`; when they arrive the marks are computed
again. Without document symbols, or when no symbol around the cursor is in the tree, the
innermost node whose `range` holds the line is used.

Call sites need no symbols: `fromRanges` are precise in every server tried.

Decision on `<CR>`: the spec lists "expand node / jump to definition". flowline makes
`<CR>` always jump and gives expanding its own keys (`<Space>`, `l`), so a key never
does two different things depending on the node's state.

## 8. Public interface

### 8.1 Command (`plugin/flowline.lua`)

`:Flowline [outgoing|incoming|toggle|focus|refresh|close]` with completion.
No argument = `config.direction`.

### 8.2 `<Plug>` mappings

`<Plug>(flowline-outgoing)`, `<Plug>(flowline-incoming)`, `<Plug>(flowline-toggle)`,
`<Plug>(flowline-focus)`.

### 8.3 Lua API (`require('flowline')`)

```lua
setup(opts?)                         -- options only
open(opts?)                          -- { direction?: 'outgoing'|'incoming' } from the cursor
close()  toggle()  focus()  refresh()
set_depth(n)                         -- also used by + / -
set_follow(enabled?)                 -- nil toggles; also used by f
```

Panel key actions are also available as `require('flowline.actions').<name>()`, so
`keymaps` values can be an action name or a function.

## 9. Configuration

As in the README. `config.lua` validates every field with `vim.validate()` and raises
`flowline: invalid config: …` on the first error. `config.unknown_keys()` reports typos
in `:checkhealth`.

## 10. Health (`:checkhealth flowline`)

- Neovim >= 0.11
- Clients attached to the current buffer and whether each supports
  `textDocument/prepareCallHierarchy`
- Unknown option keys

## 11. Testing

`make test` = `nvim --clean --headless -l tests/run.lua`, a dependency-free runner like
opencode-peek's.

The fake language server runs in-process: `vim.lsp.start({ cmd = function(dispatchers) … end })`
returns an RPC object that answers the three call hierarchy methods from a fixed call graph
(including a cycle `a -> b -> a`) and counts requests. This tests the real LSP path
without an external server.

Test areas:

- `tree`: add_children, recursion detection, max_nodes, set_depth flags
- `render`: lines, guides, markers, line -> node map
- loader: cache (count of requests after collapse / `-` / `+` / duplicate function), queue
  limit, stale generation dropped, error then retry
- panel lifecycle: the cases in 6.2, tab pages, `winfixbuf`
- navigation: jump / preview / call site, target window choice
- follow: a function in the tree is marked without re-rooting (jumps included); a function
  outside it becomes the root; no request while moving within one function; cache reused
  when going back to an earlier root
- config validation and unknown keys

CI (GitHub Actions): tests on Neovim 0.11, stable and nightly; `stylua --check`; `make typecheck`.

Checked by hand against clangd: outgoing and incoming calls, depth, recursion (`ping ->
query_database -> ping`), jump, cursor highlights (function from document symbols, call sites).

## 12. Milestones

Follows the spec's priorities.

1. Scaffold: `plugin/`, `config`, `health`, test runner, fake LSP, CI
2. LSP prepare + outgoing calls; `tree` + `render` + `panel`; one level
3. Recursive loading and global depth (`+` / `-`), loading queue
4. Expand / collapse single nodes
5. Cache, recursion marking, `max_nodes`, cancel and generations
6. Incoming calls; `t` to switch direction
7. Follow (7.1) and the per-client cache
8. Navigation polish: preview, call site, reroot, help; vimdoc; first release `v0.1.0`

## 13. Later

From the spec's future ideas, with where they would fit:

- **Exclude directories / libraries**: a `filter(item) -> boolean` option applied in `tree.add_children`
- **Search** within the tree: plain `/` already works on the buffer; a filter view later
- **Both directions together**: a second section in the same panel
- **Export** as Mermaid: walk the loaded tree, write to a register or buffer
- **Floating window** layout as an alternative to the side panel
- **Choosing the client** when several support call hierarchy
