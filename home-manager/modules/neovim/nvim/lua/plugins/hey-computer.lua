-- TODO: Move this plugin into a standalone repository: nvim-hey-computer
-- Local virtual lazy.nvim spec for Ask Computer (`hey-computer`) integration
return {
  name = "hey-computer",
  dir = vim.fn.stdpath("config") .. "/lua/hey-computer",
  virtual = true,
  event = "VeryLazy",
  cond = function()
    return vim.fn.executable("hey-computer") == 1
  end,
  config = function()
    require("hey-computer").setup()
  end,
}
