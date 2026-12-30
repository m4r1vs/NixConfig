{
  config,
  lib,
  pkgs,
  scripts,
  ...
}: let
  menus = import ./lib.nix {inherit config lib pkgs scripts;};
  cfg = config.services.configured.hyprsunset;
in {
  config = lib.mkIf (menus.enabled && cfg.enable) {
    programs.wayland-shell.menus.nightlight =
      menus.rust "nightlight" {
        nightlight = "${scripts.nightlight}";
        day_temperature = cfg.dayTemperature;
      }
      // {
        view = {
          id = "main";
          columns = 2;
          input = "query";
          sort = "none";
          follow = true;
          placeholder = "Preset, Kelvin or %…";
          icon.name = "evening";
        };
      };
  };
}
