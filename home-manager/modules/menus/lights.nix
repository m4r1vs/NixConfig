# "Manage Lights"
{
  config,
  lib,
  pkgs,
  scripts,
  ...
}: let
  menus = import ./lib.nix {inherit config lib pkgs scripts;};
  home = config.home.homeDirectory;
in {
  config = lib.mkIf (menus.enabled && config.programs.configured.openhue.enable) {
    programs.wayland-shell.menus.lights =
      menus.rust "lights" {
        # The menu talks to the bridge itself, with the address and the key that
        # `openhue setup` has written. It looks in the same places as helpers.hueBridge
        config = lib.unique (map (dir: "${dir}/config.yaml") ["${config.xdg.configHome}/openhue" "${home}/.openhue" "${home}/.config/openhue"]);
        setup = [(lib.getExe pkgs.ghostty) "--class=ghostty.openhue" "--wait-after-command=true" "-e" (lib.getExe pkgs.openhue-cli) "setup"];
      }
      // {
        view = {
          id = "main";
          layout = "tiles";
          columns = 3;
          input = "query";
          sort = "none";
          placeholder = "Select a Room…";
          icon.name = "light-on";
          busy = true;
        };
      };
  };
}
