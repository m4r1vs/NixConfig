# Lightweight periodic battery drain sampler for the powermode menu.
# Records real observed discharge curves and per-mode drain rates to
# ~/.local/state/powermode/battery.json without running any persistent daemon.
{
  config,
  host,
  lib,
  osConfig ? {},
  scripts,
  ...
}: let
  enabled = (!host.isDarwin) && ((osConfig.configured.laptop.enable or false) || host.hasPowerProfiles);
in {
  config = lib.mkIf enabled {
    systemd.user.services.powermode-battery = {
      Unit = {
        Description = "Sample battery level and power mode for powermode menu";
        ConditionACPower = false;
        ConditionPathExistsGlob = "/sys/class/power_supply/BAT*";
      };
      Service = {
        Type = "oneshot";
        ExecStart = "${scripts.powermode} sample";
        Environment = [
          "POWERMODE_BATTERY_STATE=${config.xdg.stateHome}/powermode/battery.json"
        ];
      };
    };

    systemd.user.timers.powermode-battery = {
      Unit = {
        Description = "Periodic battery drain sampler for powermode menu";
        ConditionPathExistsGlob = "/sys/class/power_supply/BAT*";
      };
      Timer = {
        OnBootSec = "2min";
        OnUnitActiveSec = "10min";
        AccuracySec = "30s";
      };
      Install.WantedBy = ["timers.target"];
    };
  };
}
