-- Ask Computer (`hey-computer`) Neovim integration
return {
  "m4r1vs/nvim-hey-computer",
  main = "hey-computer",
  event = "VeryLazy",
  cond = function()
    return vim.fn.executable("hey-computer") == 1
  end,
  opts = {},
}
