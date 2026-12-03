{
  lib,
  config,
  pkgs,
  scripts,
  ...
}:
with lib; let
  cfg = config.services.configured.rain-blur;
  darkman = config.services.configured.darkman;
in {
  options.services.configured.rain-blur = {
    enable = mkEnableOption "Switch Hyprland blur to animated raindrops when it is raining";
    latitude = mkOption {
      type = types.float;
      default = darkman.latitude;
      description = "Latitude for Open-Meteo rain lookups.";
    };
    longitude = mkOption {
      type = types.float;
      default = darkman.longitude;
      description = "Longitude for Open-Meteo rain lookups.";
    };
    interval = mkOption {
      type = types.str;
      default = "hourly";
      description = "Systemd OnCalendar schedule for checking current rain conditions.";
    };
  };

  config = mkIf cfg.enable {
    home.packages = [
      (pkgs.writeShellScriptBin "rain-blur" ''exec ${scripts.rain-blur} "$@"'')
    ];

    systemd.user.services.rain-blur = {
      Unit = {
        Description = "Sync Hyprland raindrop blur with current local weather";
        ConditionEnvironment = "WAYLAND_DISPLAY";
        After = [config.wayland.systemd.target];
        PartOf = [config.wayland.systemd.target];
      };
      Service = {
        Type = "oneshot";
        ExecStart = "${scripts.rain-blur} sync";
      };
      Install.WantedBy = [config.wayland.systemd.target];
    };

    systemd.user.timers.rain-blur = {
      Unit = {
        Description = "Hourly weather check for Hyprland raindrop blur";
        PartOf = [config.wayland.systemd.target];
      };
      Timer = {
        OnCalendar = cfg.interval;
        RandomizedDelaySec = "2m";
        AccuracySec = "1m";
      };
      Install.WantedBy = [config.wayland.systemd.target];
    };
  };
}
