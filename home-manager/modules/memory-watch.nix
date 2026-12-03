{
  lib,
  config,
  pkgs,
  scripts,
  ...
}:
with lib; let
  cfg = config.services.configured.memory-watch;
  hcBin =
    if cfg.heyComputer.enable && (config.programs ? hey-computer) && (config.programs.hey-computer.enable or false)
    then getExe config.programs.hey-computer.package
    else "";
  hcEnableStr =
    if cfg.heyComputer.enable
    then "1"
    else "0";
  # Settings for the daemon (service Environment) and the memory-watch
  # command, which keeps any value already set in the caller's environment
  env =
    [
      (nameValuePair "MEMORY_WATCH_WARN_AVAIL_PCT" (toString cfg.warnMemAvailablePct))
      (nameValuePair "MEMORY_WATCH_CRIT_AVAIL_PCT" (toString cfg.criticalMemAvailablePct))
      (nameValuePair "MEMORY_WATCH_WARN_SWAP_PCT" (toString cfg.warnSwapUsedPct))
      (nameValuePair "MEMORY_WATCH_PSI_WARN" (toString cfg.psiWarnThreshold))
      (nameValuePair "MEMORY_WATCH_POLL_SECS" (toString cfg.pollIntervalSecs))
      (nameValuePair "MEMORY_WATCH_COOLDOWN_SECS" (toString cfg.cooldownSecs))
      (nameValuePair "MEMORY_WATCH_HC_ENABLE" hcEnableStr)
      (nameValuePair "MEMORY_WATCH_HC_COOLDOWN_SECS" (toString cfg.heyComputer.cooldownSecs))
      (nameValuePair "MEMORY_WATCH_HC_MIN_AVAIL_PCT" (toString cfg.heyComputer.minAvailPctForAgent))
    ]
    ++ optional (hcBin != "") (nameValuePair "MEMORY_WATCH_HC_BIN" hcBin);
  memoryWatchBin = pkgs.writeShellScriptBin "memory-watch" ''
    ${concatMapStrings (e: ''
        export ${e.name}="''${${e.name}:-${e.value}}"
      '')
      env}
    exec ${scripts.memory-watch} "$@"
  '';
in {
  options.services.configured.memory-watch = {
    enable = mkEnableOption "Proactive memory pressure watcher and OOM incident logger";

    warnMemAvailablePct = mkOption {
      type = types.ints.between 1 99;
      default = 20;
      description = "MemAvailable percentage at or below which memory-watch enters warning state.";
    };

    criticalMemAvailablePct = mkOption {
      type = types.ints.between 1 99;
      default = 12;
      description = "MemAvailable percentage at or below which memory-watch enters critical state (when swap or PSI is also elevated).";
    };

    warnSwapUsedPct = mkOption {
      type = types.ints.between 1 100;
      default = 70;
      description = "Swap-used percentage contributing to warning state when MemAvailable is also reduced.";
    };

    psiWarnThreshold = mkOption {
      type = types.numbers.nonnegative;
      default = 25.0;
      description = "Memory PSI 'some avg10' threshold at or above which memory-watch enters warning state.";
    };

    pollIntervalSecs = mkOption {
      type = types.ints.positive;
      default = 5;
      description = "Polling interval in seconds for the memory-watch daemon.";
    };

    cooldownSecs = mkOption {
      type = types.ints.positive;
      default = 300;
      description = "Minimum interval in seconds between repeated pressure notifications while still elevated.";
    };

    heyComputer = {
      enable = mkOption {
        type = types.bool;
        default = config.programs.configured.hey-computer.enable;
        description = "Whether to escalate sustained early warnings and post-OOM recoveries to hey-computer in the background.";
      };

      cooldownSecs = mkOption {
        type = types.ints.positive;
        default = 1800;
        description = "Minimum interval in seconds between hey-computer background escalations.";
      };

      minAvailPctForAgent = mkOption {
        type = types.ints.between 1 99;
        default = 12;
        description = "Minimum MemAvailable percentage required before launching a hey-computer background turn.";
      };
    };
  };

  config = mkIf cfg.enable {
    home.packages = [memoryWatchBin];

    systemd.user.services.memory-watch = {
      Unit = {
        Description = "Proactive memory pressure watcher and OOM incident logger";
        PartOf = ["graphical-session.target"];
        After = ["graphical-session.target"];
      };
      Service = {
        ExecStart = "${scripts.memory-watch} watch";
        Restart = "on-failure";
        RestartSec = 5;
        MemoryMax = "32M";
        OOMScoreAdjust = -100;
        Environment = map (e: "${e.name}=${e.value}") env;
      };
      Install = {
        WantedBy = ["graphical-session.target"];
      };
    };
  };
}
