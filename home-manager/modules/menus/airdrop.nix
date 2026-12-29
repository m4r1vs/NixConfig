# Menu "airdrop", see ../../scripts/rofi-airdrop
{
  config,
  lib,
  pkgs,
  scripts,
  ...
}: let
  menus = import ./lib.nix {inherit config lib pkgs scripts;};
in {
  config = lib.mkIf (menus.enabled && config.programs.configured.airdrop.enable) {
    programs.wayland-shell.menus.airdrop =
      menus.program ["${scripts.rofi-airdrop}" "menu"]
      // {
        view = {
          id = "main";
          columns = 2;
          search = "title";
          placeholder = "AirDrop…";
          icon.name = "share";
          busy = true;
        };
      };
  };
}
