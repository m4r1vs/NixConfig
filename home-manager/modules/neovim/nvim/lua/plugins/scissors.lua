-- Quickly create and save snippets
local nixconfig = require("nixconfig")

return {
  "chrisgrieser/nvim-scissors",
  -- Needs a writable snippet directory, i.e. a checkout of this flake
  cond = nixconfig.checkout ~= nil,
  dependencies = "nvim-telescope/telescope.nvim",
  keys = {
    { "<leader>ne", "<cmd>ScissorsEditSnippet<CR>",   desc = "Edit Snippet" },
    { "<leader>na", "<cmd>ScissorsAddNewSnippet<CR>", mode = "x",           desc = "Add Snippet" },
  },
  opts = {
    telescope = {
      alsoSearchSnippetBody = true,
    },
    snippetDir = nixconfig.snippets,
    backdrop = {
      enabled = false,
    }
  },
}
