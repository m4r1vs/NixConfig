{
  config,
  lib,
  ...
}:
with lib; let
  cfg = config.configured.networking.connectivityCheck;
in {
  options.configured.networking.connectivityCheck = {
    enable = mkEnableOption ''
      NetworkManager periodic connectivity checking for captive-portal and
      limited-connectivity detection
    '';

    uri = mkOption {
      type = types.str;
      default = "https://nmcheck.gnome.org/check_network_status.txt";
      description = ''
        URI NetworkManager queries to determine full internet connectivity vs.
        a captive portal.
      '';
    };

    interval = mkOption {
      type = types.ints.unsigned;
      default = 300;
      description = ''
        Interval in seconds between NetworkManager connectivity checks.
      '';
    };
  };

  config = mkIf cfg.enable {
    networking.networkmanager.settings.connectivity = {
      enabled = true;
      uri = cfg.uri;
      interval = cfg.interval;
    };
  };
}
