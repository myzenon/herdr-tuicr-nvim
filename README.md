# herdr-tuicr-nvim

Review code with [tuicr](https://github.com/agavra/tuicr) right beside your AI agent in
herdr, comment from tuicr **or** Neovim, and send
all comments to the agent with one key.

- **herdr plugin**: opens tuicr in a split next to the focused agent pane, sends the
  comments into the agent's input (not submitted), clears them, and focuses the agent.
  tuicr stays open, and you can have several reviews at once.
- **Neovim plugin**: shows the review comments as boxes under the code, and lets you add,
  delete, list and send them. Comments are stored in the tuicr session, so tuicr and
  Neovim see the same list.

> Early stage: built for my own workflow, expect changes.

## Requirements

- herdr >= 0.9
- tuicr (with the `tuicr review` CLI)
- `jq`, `git`, bash >= 4 (on macOS: `brew install bash`)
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

1. Focus your agent pane and press `prefix+r`. A popup asks for the folder:
   Enter = the agent's current folder, or type a relative path.
2. tuicr opens beside the agent on the uncommitted changes. Comment as usual;
   `e` opens the file in your editor (set `editor` in tuicr's config).
3. In Neovim, `<leader>rc` comments on the line or visual range.
4. Press `prefix+s` in the tuicr pane, or `<leader>rs` in Neovim, to send everything to
   the agent. The comments are cleared, the agent pane gets focus, and tuicr stays open.
5. Quit tuicr to close the pane: `q` keeps your comments in tuicr, `ZZ` / `:wq` sends
   what is left first.

In the folder popup: Enter = open, Esc = cancel, Tab = complete a folder,
Ctrl+W = delete the last path part, Ctrl+U = clear. The buttons are clickable.

Comments made in Neovim before tuicr has a session wait in
`~/.local/state/herdr-tuicr-nvim/pending/` and are sent together with tuicr's.

## License

MIT
