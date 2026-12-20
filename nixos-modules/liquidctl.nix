{
  lib,
  config,
  pkgs,
  ...
}: let
  cfg = config.configured.liquidctl;

  curvePointType = lib.types.submodule {
    options = {
      temp = lib.mkOption {
        type = lib.types.ints.between 0 100;
        description = "Liquid/sensor temperature in °C.";
      };
      duty = lib.mkOption {
        type = lib.types.ints.between 0 100;
        description = "Fan duty cycle percentage (0–100).";
      };
    };
  };

  deviceType = lib.types.submodule {
    options = {
      match = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "H150i Pro";
        description = "Substring passed to `liquidctl --match` to target this device.";
      };

      initialize = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Run `liquidctl initialize` for this device before applying curves.";
      };

      pumpMode = lib.mkOption {
        type = lib.types.nullOr (lib.types.enum ["quiet" "balanced" "performance" "extreme"]);
        default = null;
        description = "Optional `--pump-mode` argument passed to `liquidctl initialize`.";
      };

      fanCurves = lib.mkOption {
        type = lib.types.attrsOf (lib.types.listOf curvePointType);
        default = {};
        example = {
          fan = [
            {
              temp = 20;
              duty = 0;
            }
            {
              temp = 38;
              duty = 0;
            }
            {
              temp = 39;
              duty = 25;
            }
            {
              temp = 50;
              duty = 100;
            }
          ];
        };
        description = "Mapping of liquidctl fan channel name to (temp °C, duty %) curve points.";
      };

      extraCommands = lib.mkOption {
        type = lib.types.listOf (lib.types.listOf lib.types.str);
        default = [];
        description = "Additional argument lists to run via `liquidctl` for this device.";
      };
    };
  };

  deviceCommands = dev: let
    matchArgs = lib.optionals (dev.match != null) ["--match" dev.match];
    initCmd = lib.optionals dev.initialize [
      (
        matchArgs
        ++ ["initialize"]
        ++ lib.optionals (dev.pumpMode != null) ["--pump-mode" dev.pumpMode]
      )
    ];
    curveCmds =
      lib.mapAttrsToList (
        channel: points:
          matchArgs
          ++ ["set" channel "speed"]
          ++ lib.concatMap (p: [(toString p.temp) (toString p.duty)]) points
      )
      dev.fanCurves;
    extraCmds = map (args: matchArgs ++ args) dev.extraCommands;
  in
    initCmd ++ curveCmds ++ extraCmds;

  allCommands = lib.concatMap deviceCommands cfg.devices;

  applyScript = pkgs.writeShellApplication {
    name = "liquidctl-apply";
    runtimeInputs = [cfg.package];
    text =
      lib.concatMapStringsSep "\n" (
        args: "liquidctl ${lib.escapeShellArgs args}"
      )
      allCommands;
  };
in {
  options.configured.liquidctl = {
    enable = lib.mkEnableOption "Daemonless one-shot liquidctl AIO cooler and fan control";

    package = lib.mkPackageOption pkgs "liquidctl" {};

    devices = lib.mkOption {
      type = lib.types.listOf deviceType;
      default = [];
      description = "Devices to initialize and configure via one-shot liquidctl commands at boot and resume.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [cfg.package];
    services.udev.packages = [cfg.package];

    systemd.services.liquidctl-apply = lib.mkIf (allCommands != []) {
      description = "Apply liquidctl cooler and fan settings (one-shot)";
      wantedBy = [
        "multi-user.target"
        "suspend.target"
        "hibernate.target"
        "hybrid-sleep.target"
        "suspend-then-hibernate.target"
      ];
      after = [
        "local-fs.target"
        "suspend.target"
        "hibernate.target"
        "hybrid-sleep.target"
        "suspend-then-hibernate.target"
      ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe applyScript;
      };
    };
  };
}
