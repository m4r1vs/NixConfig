{
  lib,
  config,
  osConfig,
  host,
  scripts,
  ...
}: let
  cfg = config.services.configured.auto-upgrade;
  # Weekly/monthly timers with Persistent=true and ConditionACPower=true skip an
  # entire period whenever a laptop wakes up on battery. Trigger daily and let
  # the script enforce the minimum interval via its last-success timestamp.
  cadence =
    {
      weekly = {
        timer = "daily";
        minIntervalSecs = 604800;
      };
      monthly = {
        timer = "daily";
        minIntervalSecs = 2592000;
      };
    }.${
      cfg.schedule
    } or {
      timer = cfg.schedule;
      minIntervalSecs = 0;
    };
in {
  options.services.configured.auto-upgrade = {
    enable = lib.mkEnableOption "Scheduled flake update and automatic boot rebuild with notifications";
    schedule = lib.mkOption {
      type = lib.types.str;
      default = "daily";
      example = "weekly";
      description = "How often to look for updates, as a systemd calendar expression. A run that was missed while the machine was off is made up for.";
    };
  };
  config = lib.mkIf (cfg.enable && host.isLinux) {
    assertions = [
      {
        assertion = osConfig.services.configured.auto-upgrade.enable;
        message = "Home Manager auto-upgrade requires NixOS services.configured.auto-upgrade.enable = true.";
      }
    ];

    systemd.user.services.auto-upgrade = {
      Unit = {
        Description = "Automated NixOS Flake Update and Boot Rebuild";
        After = ["graphical-session.target"];
        ConditionACPower = true;
      };
      Service = {
        ExecStart = "${scripts.auto-upgrade}";
        Type = "oneshot";
        Environment = lib.optional (cadence.minIntervalSecs > 0) "AUTO_UPGRADE_MIN_INTERVAL_SECS=${toString cadence.minIntervalSecs}";
      };
    };

    systemd.user.timers.auto-upgrade = {
      Unit = {
        Description = "Timer for Automated Flake Update";
      };
      Timer = {
        OnCalendar = cadence.timer;
        Persistent = true;
      };
      Install = {
        WantedBy = ["timers.target"];
      };
    };
  };
}
