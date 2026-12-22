# flowline.nvim

Explore function call hierarchies in a side panel, powered by LSP.

> **Status:** early development. The interface described below may change before 1.0.

Put the cursor on a function and open flowline: a panel on the right shows the
functions it calls (or the functions that call it) as a tree. Expand and collapse
nodes, change the depth of the whole tree, and jump to any function without losing
your place in the tree.

```text
▾ main                    main.go:12
├─▾ authenticate          auth.go:30
│ ├── getSession          session.go:8
│ └── validateToken       token.go:44
├─▸ execute               exec.go:5
└── logger                log.go:3
```

- Uses the LSP Call Hierarchy requests, so it works with any language server that
  supports them, without language-specific code
- Outgoing calls (what this function calls) and incoming calls (who calls this function)
- Children are fetched asynchronously, cached, and never requested twice
- Recursive calls are detected and marked instead of expanded forever
- Pure Lua, no dependencies

## Requirements

- Neovim 0.11 or later
- A language server that supports `textDocument/prepareCallHierarchy`
  (for example rust-analyzer, gopls, clangd, lua-language-server, typescript-language-server, pyright)

## Installation

With [vim.pack](https://neovim.io/doc/user/pack.html) (Neovim 0.12+):

```lua
vim.pack.add({ 'https://github.com/fuyuz/flowline.nvim' })
```

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{ 'fuyuz/flowline.nvim' }
```

The plugin works without calling `setup()`. It creates no global keymaps; map the
`<Plug>` mappings to keys you like:

```lua
vim.keymap.set('n', '<leader>fo', '<Plug>(flowline-outgoing)')
vim.keymap.set('n', '<leader>fi', '<Plug>(flowline-incoming)')
vim.keymap.set('n', '<leader>ft', '<Plug>(flowline-toggle)')
```

## Usage

| Command               | What it does                                                   |
| --------------------- | -------------------------------------------------------------- |
| `:Flowline`           | Show outgoing calls of the function under the cursor           |
| `:Flowline incoming`  | Show incoming calls of the function under the cursor           |
| `:Flowline toggle`    | Open or close the panel, keeping the current tree              |
| `:Flowline focus`     | Move the cursor to the panel                                   |
| `:Flowline refresh`   | Fetch the tree again, keeping expanded nodes expanded          |
| `:Flowline close`     | Close the panel                                                |

In the panel:

| Key       | Action                                                  |
| --------- | ------------------------------------------------------- |
| `<CR>`    | Jump to the function's definition                       |
| `p`       | Preview the definition, keeping the cursor in the panel |
| `c`       | Jump to the call site                                   |
| `<Space>` | Expand or collapse the node                             |
| `l` / `h` | Expand the node / collapse it, or go to its parent      |
| `+` / `-` | Increase / decrease the depth of the whole tree         |
| `t`       | Switch between outgoing and incoming calls              |
| `f`       | Turn following the cursor on or off                     |
| `R`       | Make the node under the cursor the new root             |
| `r`       | Refresh                                                 |
| `q`       | Close the panel                                         |
| `?`       | Show the keys                                           |

As you move in the code, the panel highlights where you are: the function the cursor
is in, and the functions called on the cursor line. When they are inside a collapsed
node, that node is underlined instead. This needs no extra request to the call
hierarchy; flowline asks the server for the functions of the current file
(`textDocument/documentSymbol`) once per change, because some servers (clangd) give
only the name's position for calls.

The tree stays as it is while you move between files; it changes only when you open
flowline on another function. With follow on (`f`), it tracks the cursor in your code
instead: when the cursor rests in a function that is already in the tree, that node is
selected (the call on the cursor line, if there is one); when it rests in any other
function, that function becomes the new root. Jumping from the panel never replaces the tree, since the target is
always in it.

## Configuration

`setup()` only changes options. These are the defaults:

```lua
require('flowline').setup({
  direction = 'outgoing', -- 'outgoing' | 'incoming'
  depth = 2,              -- levels shown below the root when the tree opens
  max_depth = 8,          -- `+` stops here
  max_nodes = 2000,       -- stop loading once the tree has this many nodes
  max_concurrent_requests = 8,
  prefetch = true,        -- load one level below, so collapsed nodes show if they call anything
  follow = false,         -- follow the cursor in the code (see below)
  highlight_cursor = true, -- highlight the nodes at the cursor position in the code
  path_display = 'basename', -- 'basename' | 'relative'
  panel = {
    position = 'right',   -- 'right' | 'left'
    width = 0.3,          -- a fraction of the screen below 1, else columns
    enter = true,         -- move the cursor to the panel when it opens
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
})
```

Set a key to `false` to disable it. The panel buffer has the filetype `flowline`,
so you can change its local options in `ftplugin/flowline.lua` or a `FileType` autocmd.

Run `:checkhealth flowline` to check the installation and the language servers
attached to the current buffer. The full documentation is in `:help flowline`.

## Development

```sh
make test       # runs the tests against an in-process fake language server
make typecheck  # needs lua-language-server
make lint       # needs stylua
```

## License

[MIT](LICENSE)
