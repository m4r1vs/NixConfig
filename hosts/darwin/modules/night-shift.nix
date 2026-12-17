{
  lib,
  config,
  pkgs,
  systemArgs,
  ...
}:
with lib; let
  cfg = config.services.configured.night-shift;
  nightlight = "${pkgs.nightlight}/bin/nightlight";
in {
  /*
  macOS counterpart of the Linux night light (home-manager/modules/hyprsunset.nix:
  6500 K by day, 3800 K at night, ramping between solar elevation -6° and +6°).
  A launchd agent runs night-shift-sync every 5 minutes, which computes the
  same curve (helpers.solarTarget) and sets Night Shift through the
  `nightlight` CLI (Night Shift has no defaults key; it lives in
  CoreBrightness per user). macOS's own sunset schedule stays off so it does
  not toggle on its own.
  */
  options.services.configured.night-shift = {
    enable = mkEnableOption "Night Shift following the hyprsunset solar curve";
    calibration = mkOption {
      type = types.listOf (types.submodule {
        options = {
          kelvin = mkOption {
            type = types.ints.between 1000 6500;
            description = "Colour temperature hyprsunset applies on Linux.";
          };
          strength = mkOption {
            type = types.ints.between 0 100;
            description = "Night Shift strength that looks the same (0 = less warm, 100 = more warm).";
          };
        };
      });
      # Apple does not document which colour temperature a strength maps to, so
      # these were matched by eye side by side against worknix's built-in panel
      # (both with an equal white at identity, True Tone off). Each strength is
      # the middle of the range that looked equal, bracketed by visibly cooler
      # and warmer values: 5100 K 11 < 18 < 25, 4400 K 21 < 28-35 < 42,
      # 3800 K 42 < 50 < 60. Night Shift at strength 0 already looks like
      # ~5800 K (a single comparison). The linear 6000-3500 K guess from
      # nightlight's GNOME backend (88 for 3800 K) came out far too warm and red.
      default = [
        {
          kelvin = 5800;
          strength = 0;
        }
        {
          kelvin = 5100;
          strength = 18;
        }
        {
          kelvin = 4400;
          strength = 32;
        }
        {
          kelvin = 3800;
          strength = 50;
        }
      ];
      description = ''
        Night Shift strengths that match hyprsunset colour temperatures,
        interpolated linearly (and extrapolated past the warmest point).
        Above halfway between the day temperature and the coolest point,
        Night Shift is off.
      '';
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = length cfg.calibration >= 2;
        message = "services.configured.night-shift.calibration needs at least two points.";
      }
    ];

    # lib.hm only exists inside home-manager modules
    home-manager.users.${systemArgs.username} = {
      config,
      lib,
      scripts,
      ...
    }: {
      # night-shift-sync drives Night Shift; a running macOS schedule would
      # switch it on and off at sunset and sunrise on its own. Warn instead of
      # failing activation (e.g. on a fresh Mac)
      home.activation.nightShift = lib.hm.dag.entryAfter ["writeBoundary"] ''
        if [ "$(${nightlight} schedule 2>/dev/null || true)" != "off" ]; then
          run ${nightlight} schedule stop || warnEcho "nightlight could not stop the Night Shift schedule"
        fi
      '';

      launchd.agents.night-shift-sync = {
        enable = true;
        config = {
          ProgramArguments = ["${scripts.night-shift-sync}"];
          # Every 5 minutes in step with worknix's *:0/5 timer. Unlike
          # StartInterval, calendar firings missed during sleep run on wake
          StartCalendarInterval = genList (i: {Minute = i * 5;}) 12;
          RunAtLoad = true;
          ProcessType = "Background";
          StandardOutPath = "${config.home.homeDirectory}/Library/Logs/night-shift-sync.log";
          StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/night-shift-sync.log";
        };
      };
    };
  };
}
