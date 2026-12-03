-- Start a live-preview server for typst projects and sync the cursor.

return {
  "chomosuke/typst-preview.nvim",
  -- websocat and tinymist are only installed on the full profile
  cond = require("nixconfig").full,
  ft = { "typst" },
  opts = {
    invert_colors = "auto",
    dependencies_bin = {
      ['websocat'] = "websocat",
      ['tinymist'] = 'tinymist'
    },
  },
  init = function()
    vim.api.nvim_create_autocmd("FileType", {
      pattern = "typst",
      callback = function()
        vim.keymap.set("n", "<localleader>ll", ":TypstPreviewToggle<CR>", {
          buffer = true,
          silent = true,
          desc = "Toggle Preview of Typst document"
        })
      end
    })
  end
}
