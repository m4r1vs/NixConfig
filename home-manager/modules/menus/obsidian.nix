{
  config,
  lib,
  pkgs,
  scripts,
  systemArgs,
  ...
}: let
  menus = import ./lib.nix {inherit config lib pkgs scripts;};
  # Without a vault the menu says so
  vault = systemArgs.obsidianVault or "Obsidian Vault";
in {
  config = lib.mkIf menus.enabled {
    programs.wayland-shell.menus.obsidian =
      menus.rust "obsidian" {
        name = vault;
        vault = "${config.home.homeDirectory}/Documents/${vault}";
      }
      // {
        view = {
          id = "main";
          accent = "secondary";
          input = "query";
          search = "title";
          sort = "none";
          preview = true;
          placeholder = "Open Obsidian Note…";
          icon.name = "obsidian";
        };
      };
  };
}
