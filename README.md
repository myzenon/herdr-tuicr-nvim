# herdr-tuicr-nvim

Review code with [tuicr](https://github.com/agavra/tuicr) right beside your AI agent in
herdr, comment from tuicr **or** Neovim, and send
all comments to the agent with one key.

- **herdr plugin**: opens tuicr in a split next to the focused agent pane, sends the
  comments into the agent's input (not submitted), clears them, and focuses the agent.
  tuicr stays open, and you can have several reviews at once.
- **Neovim plugin**: attaches to a tuicr review, shows its comments as boxes under the
  code, and lets you add, delete, list and send them. tuicr shows only the change;
  Neovim comments on any file:
  - a comment on a changed file goes into tuicr's review (seen in tuicr and Neovim)
  - a comment on any other file goes into an all-files tuicr review (`tuicr -A`) that
    Neovim runs in a background herdr tab (seen in Neovim only)

  Sending sends both together and clears both.

> Early stage: built for my own workflow, expect changes.

## Requirements

- herdr >= 0.9
- tuicr (with the `tuicr review` CLI)
- `jq`, `git`, `fzf` (to pick an agent when there are several)
- bash >= 4 first in herdr's `PATH` (macOS ships 3.2: `brew install bash`)
- Neovim >= 0.10 (for the Neovim part)

## Install

### herdr

```sh
herdr plugin install myzenon/herdr-tuicr-nvim
```

Then bind the actions in `~/.config/herdr/config.toml`:

```toml
[[keys.command]]
key = "prefix+r"
type = "plugin_action"
command = "herdr-tuicr-nvim.open"
description = "review with tuicr"

[[keys.command]]
key = "prefix+s"
type = "plugin_action"
command = "herdr-tuicr-nvim.send"
description = "send tuicr comments to agent"
```

### Neovim (lazy.nvim)

```lua
{
  "myzenon/herdr-tuicr-nvim",
  cond = vim.fn.executable("tuicr") == 1,
  event = "VeryLazy",
  cmd = "ReviewSession",
  opts = {},
  keys = {
    { "<leader>rc", function() require("herdr_tuicr").add() end, mode = { "n", "x" }, desc = "Review: comment" },
    { "<leader>rs", function() require("herdr_tuicr").send() end, desc = "Review: send to agent" },
    { "<leader>rl", function() require("herdr_tuicr").list() end, desc = "Review: list comments" },
    { "<leader>rd", function() require("herdr_tuicr").delete() end, desc = "Review: delete comment" },
  },
}
```

Options (defaults):

```lua
opts = {
  sign = "󰆉", -- gutter marker on the first commented line
  max_width = 80, -- widest the comment box gets
  hl = { border = "DiagnosticInfo", text = "Normal", sign = "DiagnosticInfo" },
}
```

## Usage

Neovim always works on **one attached tuicr review**. There are two ways in:

**From tuicr (herdr)**

1. Focus your agent pane and press `prefix+r`. A popup asks for the folder:
   it is filled in with the agent's current folder; Enter opens it, or edit it first
   (a relative path works too).
2. tuicr opens beside the agent on the uncommitted changes. Comment as usual.
3. `e` opens the file in Neovim (set `editor = "nvim"` in tuicr's config), already
   attached to this review.

**From Neovim**

`:ReviewSession` lists:

- `New: comment anywhere (all files)`: only free comments, for when you drive the code
  in Neovim and talk to the agent about any line
- `New: uncommitted changes` / `New: commits…` / `New: pull request…`: starts tuicr in a
  background herdr tab and attaches to the new review
- `Open: …`: the existing tuicr reviews of this repo (`● open in tuicr` when a tuicr pane
  has it open)
- when attached: `Show tuicr`, `End review` (close the tuicr Neovim started), `Detach`

**Then**

- `<leader>rc` comments on the line or visual range (only while attached), `<leader>rd`
  deletes, `<leader>rl` lists.
- `prefix+s` in the tuicr pane, or `<leader>rs` in Neovim, sends the review's comments to
  the agent. They are cleared, the agent pane gets focus, and tuicr stays open.
- Quit tuicr to close its pane: `q` keeps the comments in tuicr, `ZZ` / `:wq` sends what
  is left first.

The agent: the one the review was opened beside or sent to before, else the only agent in
the workspace, else you pick one on the first send (remembered for the review).

Files must be tracked by git to take comments (`git add -N <file>` for a new file).

In the folder popup: Enter = open, Esc = cancel, Tab = complete a folder,
Ctrl+W = delete the last path part, Ctrl+U = clear, arrows / Ctrl+A / Ctrl+E = move.
The buttons are clickable.

## License

MIT
