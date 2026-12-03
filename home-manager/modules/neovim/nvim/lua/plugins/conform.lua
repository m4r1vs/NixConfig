-- Automatically run the configured formatter on save
return {
  "stevearc/conform.nvim",
  event = { "BufWritePre" },
  cmd = { "ConformInfo" },
  keys = {
    {
      "<leader>rf",
      function()
        require("conform").format({ async = true })
      end,
      mode = { "n" },
      desc = "Format buffer",
    },
  },
  -- This will provide type hinting with LuaLS
  ---@module "conform"
  opts = {
    notify_no_formatters = false,
    -- lsp_format is an option, not a formatter: "prefer" formats with the LSP
    -- only, "last" runs it after the listed formatters. zsh has no entry since
    -- shfmt's zsh dialect cannot parse all of it yet.
    formatters_by_ft = {
      bash = { "shfmt" },
      css = { "prettierd", "prettier", stop_after_first = true },
      go = { "goimports", "gofmt" },
      javascript = { "prettierd", "prettier", stop_after_first = true },
      javascriptreact = { "prettierd", "prettier", stop_after_first = true },
      json = { lsp_format = "prefer" },
      lua = { lsp_format = "prefer" },
      markdown = { "rumdl" },
      nix = { "alejandra" },
      python = { "isort", "black" },
      rust = { "rustfmt", lsp_format = "fallback" },
      sh = { "shfmt" },
      scss = { "prettierd", "prettier", stop_after_first = true },
      svelte = { "prettierd", "prettier", stop_after_first = true },
      typescript = { "prettierd", "prettier", stop_after_first = true },
      typescriptreact = { "prettierd", "prettier", stop_after_first = true },
      typst = { "typstyle" },
      ["_"] = { "trim_whitespace", lsp_format = "last" },
    },
    default_format_opts = {
      lsp_format = "fallback",
    },
    -- No lsp_format here: it would override the per-filetype values above
    format_on_save = {
      timeout_ms = 500,
    },
    formatters = {
      shfmt = {
        append_args = { "-i", "2" },
      },
    },
  },
}
