-- Small QOL Plugins by Folke
return {
  "folke/snacks.nvim",
  config = function(_, opts)
    -- snacks asks the terminal for its version through tmux, which leaks the
    -- reply (ESC P>|ghostty ...) into the buffer as normal mode keys: P pastes
    -- the clipboard, > indents. Its own workaround only covers tmux's
    -- "extended-keys on", not "always" (see tmux.nix), so fill in what the
    -- detection would find. See https://github.com/folke/snacks.nvim/issues/2332
    if vim.env.TMUX then
      local terminal = require("snacks.image.terminal")
      local name = vim.fn.system({ "tmux", "display-message", "-p", "#{client_termname}" })
      terminal._terminal = { terminal = vim.trim(name):gsub("^xterm%-", ""), version = "unknown" }
      terminal.transform = function(data)
        return "\027Ptmux;" .. data:gsub("\027", "\027\027") .. "\027\\"
      end
    end
    require("snacks").setup(opts)
  end,
  opts = {
    image = { enabled = true },
    bigfile = { enabled = false },
    dashboard = { enabled = false },
    explorer = { enabled = false },
    indent = { enabled = false },
    input = { enabled = false },
    picker = { enabled = false },
    notifier = { enabled = false },
    quickfile = { enabled = false },
    scope = { enabled = false },
    scroll = { enabled = false },
    statuscolumn = { enabled = false },
    words = { enabled = false },
  }
}
