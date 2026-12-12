{
  lib,
  config,
  pkgs,
  host,
  systemArgs,
  ...
}:
with lib; let
  cfg = config.programs.configured.neovim;
in {
  options.programs.configured.neovim = {
    enable = mkEnableOption "Neo VIM";
    profile = mkOption {
      type = types.enum ["minimal" "base" "full"];
      default = "full";
      description = "minimal: bare neovim for servers (no plugins, gcc, or LSPs); base: lightweight toolchain for ISOs/non-dev desktops; full: every LSP and language provider.";
    };
  };
  config = mkIf cfg.enable {
    xdg.configFile = mkIf (cfg.profile != "minimal") {
      "nvim" = {
        source = ./nvim;
        recursive = true;
      };
      # Read by nvim/lua/nixconfig.lua: the profile gates personal and dev
      # plugins, the flake path locates the writable lockfile and snippets
      "nvim/lua/nix-host.lua".text = ''
        return ${generators.toLua {} {
          inherit (cfg) profile;
          flake_path = host.flakePath;
          is_wsl = host.isWSL;
          obsidian_vault = systemArgs.obsidianVault or null;
        }}
      '';
    };
    programs.neovim = {
      enable = true;
      # Our init.lua replaces the generated one, so load HM's Lua (provider
      # paths etc.) via --cmd instead of writing it to init.lua
      sideloadInitLua = cfg.profile != "minimal";
      package = pkgs.neovim-unwrapped;
      vimAlias = true;
      defaultEditor = true;
      viAlias = true;
      coc.enable = false;
      extraPackages =
        (
          if cfg.profile == "minimal"
          then []
          else (import ./nvim-programs.nix {inherit pkgs;}).${cfg.profile}
        )
        ++ lib.optionals host.isWSL [pkgs.win32yank];
      withNodeJs = cfg.profile == "full";
      withRuby = cfg.profile == "full";
      withPython3 = cfg.profile == "full";
    };
  };
}
