{
  config,
  lib,
  scripts,
  ...
}:
with lib; let
  cfg = config.services.configured.sd-card-automount;
  serviceEnv = [
    "SD_AUTOMOUNT_MAX_WALK_DEPTH=${toString cfg.maxWalkDepth}"
    "SD_AUTOMOUNT_MOUNT_TIMEOUT=${toString cfg.mountTimeoutSeconds}"
    "SD_AUTOMOUNT_NO_FS_GRACE=${toString cfg.noFilesystemGraceSeconds}"
  ];
in {
  options.services.configured.sd-card-automount = {
    enable = mkEnableOption "Zero-idle udev-triggered SD card automount and floating Yazi launcher";

    maxWalkDepth = mkOption {
      type = types.ints.positive;
      default = 16;
      description = "Maximum directory depth for breadth-first media search on a mounted SD card.";
    };

    mountTimeoutSeconds = mkOption {
      type = types.ints.positive;
      default = 15;
      description = "Maximum seconds to wait for udisksctl mount before raising a panic notification.";
    };

    noFilesystemGraceSeconds = mkOption {
      type = types.number;
      default = 3.0;
      description = "Seconds to wait after raw SD disk detection before raising a panic notification if no mountable filesystem appears.";
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.noFilesystemGraceSeconds >= 0;
        message = "services.configured.sd-card-automount.noFilesystemGraceSeconds must be non-negative.";
      }
    ];

    # Activated on demand by udev's SYSTEMD_USER_WANTS (99-sd-card-automount.rules).
    # Intentionally omit [Install] so template units are never started directly.
    systemd.user.services = {
      "sd-card-automount@" = {
        Unit = {
          Description = "Automount SD card filesystem (%i) and open media in Yazi";
          After = ["graphical-session.target" "swaync.service"];
        };
        Service = {
          Type = "oneshot";
          ExecStart = "${scripts.sd-card-automount} --filesystem %i";
          Environment = serviceEnv;
        };
      };
      "sd-card-automount-disk@" = {
        Unit = {
          Description = "Notify on SD card insertion (%i) and guard against unreadable cards";
          After = ["graphical-session.target" "swaync.service"];
        };
        Service = {
          Type = "oneshot";
          ExecStart = "${scripts.sd-card-automount} --disk %i";
          Environment = serviceEnv;
        };
      };
      "sd-card-automount-unmount@" = {
        Unit = {
          Description = "Unmount SD card filesystem (%i) after Yazi closes";
          After = ["graphical-session.target" "swaync.service"];
        };
        Service = {
          Type = "oneshot";
          ExecStart = "${scripts.sd-card-automount} --unmount %i";
          Environment = serviceEnv;
        };
      };
    };
  };
}
