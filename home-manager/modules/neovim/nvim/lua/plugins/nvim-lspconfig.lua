-- Preconfigured settings for language servers
return {
  "neovim/nvim-lspconfig",
  dependencies = {
    "hrsh7th/cmp-nvim-lsp",
    "hrsh7th/cmp-buffer",
    "hrsh7th/cmp-path",
    "hrsh7th/cmp-cmdline",
    "hrsh7th/nvim-cmp",
    "b0o/schemastore.nvim",
    {
      "towolf/vim-helm",
      ft = { "yaml" }
    },
  },
  event = "VeryLazy",
  init = function()
    vim.api.nvim_create_autocmd("LspAttach", {
      desc = "LSP actions",
      callback = function(args)
        local client = vim.lsp.get_client_by_id(args.data.client_id)

        if client ~= nil then
          require("workspace-diagnostics").populate_workspace_diagnostics(client, args.buf)
        end

        vim.keymap.set("n", "K", "<cmd>lua vim.lsp.buf.hover({border = 'rounded'})<cr>",
          { buffer = args.buf, desc = "Hover" })
        vim.keymap.set("n", "gd", "<cmd>Telescope lsp_definitions<cr>", { buffer = args.buf, desc = "Go to Definition" })
        vim.keymap.set("n", "gD", "<C-w>v<cmd>Telescope lsp_definitions<cr>",
          { buffer = args.buf, desc = "Definition in Split" })
        vim.keymap.set("n", "gi", "<cmd>Telescope lsp_implementations<cr>",
          { buffer = args.buf, desc = "Go to Implementation" })
        vim.keymap.set("n", "go", "<cmd>Telescope lsp_type_definitions<cr>",
          { buffer = args.buf, desc = "Go to Type Definition" })
        vim.keymap.set("n", "gr", "<cmd>Telescope lsp_references<cr>", { buffer = args.buf, desc = "Go to References" })
        vim.keymap.set("n", "<C-s>", "<cmd>lua vim.lsp.buf.signature_help()<cr>",
          { buffer = args.buf, desc = "Signature Help" })
        vim.keymap.set("i", "<C-s>", "<cmd>lua vim.lsp.buf.signature_help()<cr>",
          { buffer = args.buf, desc = "Signature Help" })
        vim.keymap.set("n", "<leader>lr", "<cmd>lua vim.lsp.buf.rename()<cr>", { buffer = args.buf, desc = "Rename" })
        vim.keymap.set("n", "<leader>la", "<cmd>lua vim.lsp.buf.code_action()<cr>",
          { buffer = args.buf, desc = "Code Action" })
        vim.keymap.set("n", "<leader>lk", "<cmd>lua vim.diagnostic.jump({count=-1})<cr>",
          { buffer = args.buf, desc = "Previous Diagnostic" })
        vim.keymap.set("n", "<leader>lj", "<cmd>lua vim.diagnostic.jump({count=1})<cr>",
          { buffer = args.buf, desc = "Next Diagnostic" })
      end,
    })

    -- Tell every server what nvim-cmp can complete and that folds are line-based.
    -- '*' is merged into each server's config when it starts, so this has to
    -- be set before any server is enabled below.
    local capabilities = require("cmp_nvim_lsp").default_capabilities()
    capabilities.textDocument.foldingRange = {
      dynamicRegistration = false,
      lineFoldingOnly = true
    }
    vim.lsp.config("*", {
      capabilities = capabilities
    })

    -- Hyprland Configs
    vim.filetype.add({
      pattern = { [".*/hypr/.*%.conf"] = "hyprlang" },
    })

    -- Rasi (No lsp, just treesitter)
    vim.filetype.add({
      pattern = { [".*%.rasi"] = "rasi" },
    })

    -- Docker Compose
    vim.filetype.add({
      pattern = {
        ["docker%-compose%.yml"] = "yaml.docker-compose",
        ["docker%-compose%.yaml"] = "yaml.docker-compose",
        ["compose%.yml"] = "yaml.docker-compose",
        ["compose%.yaml"] = "yaml.docker-compose",
        ["compose/.*%.yml"] = "yaml.docker-compose",
        ["compose/.*%.yaml"] = "yaml.docker-compose",
      },
    })

    -- Helm
    vim.filetype.add({
      pattern = {
        ["values%.yaml"] = "helm",
        ["values%.yml"] = "helm",
        ["Chart%.yaml"] = "helm",
        ["Chart%.yml"] = "helm"
      },
    })

    -- Bash
    vim.lsp.config("bashls", {
      filetypes = {
        "bash", "sh", "zsh"
      }
    })

    -- Json
    vim.lsp.config("jsonls", {
      settings = {
        json = {
          format = {
            enable = true,
          },
          schemas = require("schemastore").json.schemas(),
          validate = { enable = true },
        }
      }
    })

    -- Yaml
    vim.lsp.config("yamlls", {
      settings = {
        yaml = {
          schemaStore = {
            enable = false,
            url = "",
          },
          schemas = require("schemastore").yaml.schemas(),
        },
      },
    })

    -- Haskell
    vim.lsp.config("hls", {
      filetypes = { "haskell", "lhaskell", "cabal" },
    })

    -- Servers and the executables they need. A server is only enabled once all
    -- of them are on PATH, so hosts with fewer binaries (the "base" profile in
    -- nvim-programs.nix) do not get spawn errors. Most come from
    -- nvim-programs.nix; sourcekit-lsp comes with Xcode and templ from a
    -- project's devshell.
    local servers = {
      bashls = { "bash-language-server" },
      clangd = { "clangd" },
      cssls = { "vscode-css-language-server" },
      docker_compose_language_service = { "docker-compose-langserver" },
      dockerls = { "docker-langserver" },
      eslint = { "vscode-eslint-language-server" },
      gitlab_ci_ls = { "gitlab-ci-ls" },
      golangci_lint_ls = { "golangci-lint-langserver", "golangci-lint" },
      gopls = { "gopls", "go" },
      helm_ls = { "helm_ls" },
      hls = { "haskell-language-server-wrapper" },
      html = { "vscode-html-language-server" },
      hyprls = { "hyprls" },
      jsonls = { "vscode-json-language-server" },
      lua_ls = { "lua-language-server" },
      nil_ls = { "nil" },
      nixd = { "nixd" },
      ruff = { "ruff" },
      rust_analyzer = { "rust-analyzer" },
      sourcekit = { "sourcekit-lsp" },
      svelte = { "svelteserver" },
      tailwindcss = { "tailwindcss-language-server" },
      taplo = { "taplo" },
      templ = { "templ" },
      terraformls = { "terraform-ls" },
      texlab = { "texlab" },
      tinymist = { "tinymist" },
      ty = { "ty" },
      yamlls = { "yaml-language-server" },
      zls = { "zls" },
    }

    local function enable_available_servers()
      for server, executables in pairs(servers) do
        local available = vim.iter(executables):all(function(executable)
          return vim.fn.executable(executable) == 1
        end)
        if available and not vim.lsp.is_enabled(server) then
          vim.lsp.enable(server)
        end
      end
    end

    enable_available_servers()
    -- A project's .envrc can put more servers on PATH
    vim.api.nvim_create_autocmd("User", {
      pattern = "DirenvLoaded",
      desc = "Enable LSP servers added by direnv",
      callback = enable_available_servers,
    })
  end,
}
