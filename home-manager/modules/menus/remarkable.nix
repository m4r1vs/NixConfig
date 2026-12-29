# Menu "remarkable", see ../../scripts/rofi-remarkable
{
  config,
  lib,
  pkgs,
  scripts,
  ...
}: let
  menus = import ./lib.nix {inherit config lib pkgs scripts;};
in {
  config = lib.mkIf (menus.enabled && config.programs.configured.remarkable.enable) {
    programs.wayland-shell.menus.remarkable =
      menus.program ["${scripts.rofi-remarkable}" "menu"]
      // {
        # For the ssh of a screen share
        env = ["SSH_AUTH_SOCK"];
        view = {
          id = "main";
          columns = 2;
          accent = "secondary";
          search = "title";
          placeholder = "Search reMarkable Actions…";
          icon.name = "tablet";
          busy = true;
        };
      };
  };
}
