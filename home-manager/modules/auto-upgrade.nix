{
  lib,
  config,
  osConfig,
  host,
  scripts,
  ...
}: let
  cfg = config.services.configured.auto-upgrade;
  # Daily/weekly/monthly timers with Persistent=true and ConditionACPower=true
  # skip an entire period on a battery wake, a locked screen, or an unapproved
  # 1Password SSH prompt. Trigger hourly and let the script enforce the cadence
  # via its last-success timestamp (with a 1h margin so runs do not drift).
  cadence =
    {
      daily = {
        timer = "hourly";
        minIntervalSecs = 82800;
      };
      weekly = {
        timer = "hourly";
        minIntervalSecs = 601200;
      };
      monthly = {
        timer = "hourly";
        minIntervalSecs = 2588400;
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
        Environment =
          ["AUTO_UPGRADE_SCHEDULED=1"]
          ++ lib.optional (cadence.minIntervalSecs > 0) "AUTO_UPGRADE_MIN_INTERVAL_SECS=${toString cadence.minIntervalSecs}";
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
