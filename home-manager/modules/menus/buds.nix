# Galaxy Buds: connection, audio profile and the actions of GalaxyBudsClient (pkgs/menus/src/buds.rs)
{
  config,
  lib,
  pkgs,
  scripts,
  ...
}: let
  menus = import ./lib.nix {inherit config lib pkgs scripts;};
in {
  config = lib.mkIf (menus.enabled && config.programs.configured.galaxy-buds.enable) {
    programs.wayland-shell.menus.buds =
      menus.rust "buds" {
        # The same as in scripts/connect-galaxy-buds.nix
        device = "8C:A3:EC:E5:8C:99";
        bluetoothctl = "${pkgs.bluez}/bin/bluetoothctl";
        pw_dump = "${pkgs.pipewire}/bin/pw-dump";
        pw_metadata = "${pkgs.pipewire}/bin/pw-metadata";
        busctl = "${pkgs.systemd}/bin/busctl";
        systemctl = "${pkgs.systemd}/bin/systemctl";
        galaxy_buds = "${pkgs.galaxy-buds-client}/bin/GalaxyBudsClient";
        connect = "${scripts.connect-galaxy-buds}";
      }
      // {
        view = {
          id = "main";
          columns = 2;
          search = "title";
          placeholder = "Galaxy Buds…";
          icon.name = "headphones";
          busy = true;
        };
      };
  };
}
