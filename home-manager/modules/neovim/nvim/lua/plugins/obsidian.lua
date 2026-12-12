-- Tools for browsing Obsidian Markdown files
return {
  "epwalsh/obsidian.nvim",
  -- Personal vault
  cond = function()
    local nixconfig = require("nixconfig")
    return nixconfig.full and nixconfig.obsidian_vault ~= nil
  end,
  version = "*",
  ft = "markdown",
  dependencies = {
    "nvim-lua/plenary.nvim",
  },
  keys = {
    {
      "<leader>so",
      "<cmd>ObsidianQuickSwitch<cr>",
      desc = "Search Obsidian notes",
      mode = { "n" }
    },
  },
  opts = function()
    local vault = require("nixconfig").obsidian_vault
    return {
      workspaces = {
        {
          name = "personal",
          path = "~/Documents/" .. vault,
        },
      },
      disable_frontmatter = true,
      daily_notes = {
        folder = "Journal",
        date_format = "%Y-%m-%d",
      },
      ui = {
        enable = false,
        checkboxes = {
          [" "] = { char = "󰄱", hl_group = "ObsidianTodo" },
          ["x"] = { char = "", hl_group = "ObsidianDone" },
        },
      },
      note_id_func = function(title)
        return title
      end,
      templates = {
        folder = "Templates",
        date_format = "%Y-%m-%d",
        time_format = "%H:%M",
        substitutions = {},
      },
      ---@param url string
      follow_url_func = function(url)
        vim.ui.open(url)
      end,
    }
  end,
}
