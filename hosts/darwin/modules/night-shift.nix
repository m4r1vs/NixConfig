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
  Night Shift has no defaults key; it lives in CoreBrightness per user, so the
  `nightlight` CLI sets it from a home-manager activation step. macOS computes
  sunset/sunrise from Location Services, the closest match to the solar ramp
  (it fades in over a few minutes instead of the 12° elevation window).
  */
  options.services.configured.night-shift = {
    enable = mkEnableOption "Night Shift from sunset to sunrise";
    strength = mkOption {
      type = types.ints.between 0 100;
      # Apple does not document which colour temperature a strength maps to, so
      # this was matched by eye side by side against worknix's built-in panel at
      # hyprsunset's 3800 K night target (both with an equal white at identity,
      # True Tone off). The linear 6000-3500 K guess from nightlight's GNOME
      # backend (88) came out far too warm and red.
      # Passed as a number: `nightlight temp 3800K` maps Kelvin the wrong way
      # round on macOS (3500K -> 0, the coolest setting).
      default = 50;
      description = "Night Shift warmth (System Settings > Displays > Night Shift slider, 0 = less warm, 100 = more warm).";
    };
  };

  config = mkIf cfg.enable {
    # lib.hm only exists inside home-manager modules
    home-manager.users.${systemArgs.username} = {lib, ...}: {
      home.activation.nightShift = lib.hm.dag.entryAfter ["writeBoundary"] ''
        # Only write what differs; warn instead of failing activation (e.g. on a fresh Mac)
        if [ "$(${nightlight} schedule 2>/dev/null || true)" != "sunset to sunrise" ]; then
          if run ${nightlight} schedule start; then
            # Starting the schedule after sunset leaves Night Shift off until the
            # next sunset; "until sunrise" means it is night now, so switch it on
            if [ "$(${nightlight} status 2>/dev/null || true)" = "off until sunrise" ]; then
              run ${nightlight} on || true
            fi
          else
            warnEcho "nightlight could not set the Night Shift schedule"
          fi
        fi
        # The read-back goes through a float, so accept an off-by-one
        nightShiftStrength=$(${nightlight} temp 2>/dev/null || true)
        if ! [[ "$nightShiftStrength" =~ ^[0-9]+$ ]] || (( nightShiftStrength < ${toString cfg.strength} - 1 || nightShiftStrength > ${toString cfg.strength} + 1 )); then
          run ${nightlight} temp ${toString cfg.strength} || warnEcho "nightlight could not set the Night Shift strength"
        fi
      '';
    };
  };
}
