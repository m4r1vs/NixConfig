{
  config,
  host,
  lib,
  pkgs,
  scripts,
  ...
}: let
  menus = import ./lib.nix {inherit config lib pkgs scripts;};
in {
  config = lib.mkIf (menus.enabled && host.hasPowerProfiles) {
    programs.wayland-shell.menus.powermode =
      menus.rust "powermode" {
        powermode = "${scripts.powermode}";
        # The battery, for the search field
        power_supply = "/sys/class/power_supply";
        battery_state = "${config.xdg.stateHome}/powermode/battery.json";
      }
      // {
        view = {
          id = "main";
          layout = "tiles";
          columns = 4;
          search = "title";
          placeholder = "Power Mode…";
          icon.name = "battery";
        };
      };
  };
}
