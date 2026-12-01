# projmark.nvim

Project-scoped marks for Neovim.

`a-z` marks are stored per project root and persisted to disk, while uppercase marks and special marks keep default Vim behavior.

## Motivation

In Vim, `a-z` marks are local to a buffer and `A-Z` marks are global across everything.
Neither fits the common case of "remember a few places in this project":
buffer-local marks cannot jump between files, and global marks leak across unrelated projects.

projmark.nvim sits in between. `a-z` marks can point to any file, but each project root has its own set,
so `ma` in one project never overwrites `ma` in another.

## Requirements

- Neovim >= 0.10

## Installation

lazy.nvim:

```lua
{
  "moriyoshi-kasuga/projmark.nvim",
  opts = {}
}
```

## Configuration

Default options:

```lua
require("projmark").setup({
  data_file = vim.fn.stdpath("data") .. "/projmark.json",
  project_root_order = { "git", "lsp" },
})
```

## Usage

- `ma`: set project mark `a`
- `'a`: jump to the first non-blank character of the line of project mark `a`
- `` `a ``: jump to the exact position (line and column) of project mark `a`
- `dma`: delete project mark `a`

## Project root detection

Resolved in `project_root_order` priority:

1. Git root (`.git`, searched upward from the current working directory)
2. LSP `root_dir`
