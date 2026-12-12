-- Dashboard when opening neovim without session or file
return {
  "goolord/alpha-nvim",
  dependencies = { "echasnovski/mini.icons" },
  config = function()
    local alpha = require("alpha")
    local dashboard = require("alpha.themes.dashboard")
    local nixconfig = require("nixconfig")

    dashboard.section.header.val = {
      [[⠀                                                                       ⠀]],
      [[⠀                                                                       ⠀]],
      [[⠀                                                                       ⠀]],
      [[⠀                                                                       ⠀]],
      [[⠀                                                                       ⠀]],
      [[⠀                                                                     ⠀]],
      [[⠀       ████ ██████           █████      ██                     ⠀]],
      [[⠀      ███████████             █████                             ⠀]],
      [[⠀      █████████ ███████████████████ ███   ███████████   ⠀]],
      [[⠀     █████████  ███    █████████████ █████ ██████████████   ⠀]],
      [[⠀    █████████ ██████████ █████████ █████ █████ ████ █████   ⠀]],
      [[⠀  ███████████ ███    ███ █████████ █████ █████ ████ █████  ⠀]],
      [[⠀ ██████  █████████████████████ ████ █████ █████ ████ ██████ ⠀]],
      [[⠀                                                                       ⠀]],
      [[⠀                                                                       ⠀]],
    }

    dashboard.section.header.opts.hl = "AlphaHeader"

    local buttons = {
      dashboard.button("s", "󰆋   Sessions", ":silent AutoSession search<CR>"),
      dashboard.button("u", "󰮭   Update Plugins", ":silent Lazy update<CR>"),
      dashboard.button("n", "   New Empty File", ":silent ene <BAR> startinsert <CR>"),
      dashboard.button("d", "   Dotfiles", ":silent SessionRestore " .. nixconfig.flake_path .. "<CR>"),
    }
    -- Personal vault
    if nixconfig.full and nixconfig.obsidian_vault then
      table.insert(buttons, dashboard.button("o", "󰠮   Obsidian",
        ":silent SessionRestore " .. vim.fn.expand("~") .. "/Documents/" .. nixconfig.obsidian_vault .. "<CR>"))
    end
    table.insert(buttons, dashboard.button("q", "󰛉   Quit", ":qa<CR>"))
    dashboard.section.buttons.val = buttons

    alpha.setup(dashboard.config)
  end
};
