{
  config,
  lib,
  scripts,
  ...
}:
with lib; let
  cfg = config.services.configured.battery-notify;
in {
  options.services.configured.battery-notify = {
    enable = mkEnableOption "Event-driven low and critical battery desktop notifications";

    lowPct = mkOption {
      type = types.ints.between 1 99;
      default = 15;
      description = "Battery percentage at or below which a low-battery warning notification is sent.";
    };

    criticalPct = mkOption {
      type = types.ints.between 1 99;
      default = 5;
      description = "Battery percentage at or below which a sticky critical-battery notification is sent.";
    };

    hysteresisPct = mkOption {
      type = types.ints.between 0 20;
      default = 3;
      description = "Percentage above lowPct required before resetting the low-battery notification latch while still discharging.";
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.criticalPct < cfg.lowPct;
        message = "services.configured.battery-notify.criticalPct must be strictly less than lowPct.";
      }
    ];

    systemd.user.services.battery-notify = {
      Unit = {
        Description = "Event-driven low and critical battery desktop notifications";
        PartOf = ["graphical-session.target"];
        After = ["graphical-session.target" "swaync.service"];
        ConditionPathExistsGlob = "/sys/class/power_supply/BAT*";
      };
      Service = {
        ExecStart = "${scripts.battery-notify}";
        Restart = "on-failure";
        RestartSec = 5;
        Environment = [
          "BATTERY_NOTIFY_LOW_PCT=${toString cfg.lowPct}"
          "BATTERY_NOTIFY_CRITICAL_PCT=${toString cfg.criticalPct}"
          "BATTERY_NOTIFY_HYSTERESIS_PCT=${toString cfg.hysteresisPct}"
        ];
      };
      Install = {
        WantedBy = ["graphical-session.target"];
      };
    };
  };
}
