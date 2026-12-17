{
  pkgs,
  lib,
  config,
  helpers,
  systemArgs,
  ...
}: let
  # Night Shift options of the darwin module (hosts/darwin/modules/night-shift.nix)
  nightShift = config.services.configured.night-shift or {calibration = [];};
  dayTemp = config.home-manager.users.${systemArgs.username}.services.configured.hyprsunset.dayTemperature;
  points = map (p: "${toString p.kelvin}:${toString p.strength}") nightShift.calibration;
in {
  /*
  macOS counterpart of `nightlight sync`: follows the same solar curve as
  hyprsunset and maps its colour temperature to a Night Shift strength via
  the by-eye calibration points. Run every few minutes by a launchd agent.
  */
  night-shift-sync = helpers.mkScript {
    name = "night-shift-sync";
    runtimeInputs = [pkgs.coreutils pkgs.python3];
    text =
      # bash
      ''
        nightlight=${pkgs.nightlight}/bin/nightlight
        state_dir="''${XDG_STATE_HOME:-$HOME/.local/state}/night-shift-sync"
        last_file="$state_dir/last"
        mkdir -p "$state_dir"

        ${helpers.solarTarget}

        read -r temp _ elev phase <<<"$(solar_target)"

        # Prints "off" or the Night Shift strength (0-100) for $temp
        strength=$(python3 - "$temp" "${toString dayTemp}" ${lib.escapeShellArgs points} <<'PY'
        import sys

        temp = int(sys.argv[1])
        day_temp = int(sys.argv[2])
        # Coolest (highest Kelvin, lowest strength) first
        pts = sorted(
            ((int(k), int(s)) for k, s in (a.split(":") for a in sys.argv[3:])),
            reverse=True,
        )
        k0, s0 = pts[0]
        # Night Shift at its lowest strength is already warmer than day_temp,
        # so it switches on halfway between the two
        if temp >= (day_temp + k0) / 2:
            print("off")
        elif temp >= k0:
            print(s0)
        else:
            for (k1, s1), (k2, s2) in zip(pts, pts[1:]):
                if temp >= k2:
                    break
            # Past the warmest point the loop leaves the last segment: extrapolate
            s = s1 + (s2 - s1) * (k1 - temp) / (k1 - k2)
            print(max(0, min(100, round(s))))
        PY
        )
        if [ "$strength" = off ]; then desired=off; else desired=on; fi

        current=$("$nightlight" status 2>/dev/null || true)
        current=''${current%% *}
        case "$current" in
          on | off) ;;
          *)
            echo "night-shift-sync: cannot read the Night Shift status" >&2
            exit 1
            ;;
        esac
        last=$(cat "$last_file" 2>/dev/null || true)

        # A toggle by hand (Control Center) holds until the curve next switches
        # between off and on, like macOS's own "off until sunrise"
        if [ -n "$last" ] && [ "$current" != "$last" ] && [ "$desired" = "$last" ]; then
          echo "$phase ''${elev}° ''${temp}K: Night Shift toggled by hand, leaving it $current"
          exit 0
        fi

        if [ "$desired" = on ]; then
          # The read-back goes through a float, so accept an off-by-one
          cur_strength=$("$nightlight" temp 2>/dev/null || true)
          if ! [[ "$cur_strength" =~ ^[0-9]+$ ]] || ((cur_strength < strength - 1 || cur_strength > strength + 1)); then
            "$nightlight" temp "$strength"
          fi
          [ "$current" = on ] || "$nightlight" on
        else
          [ "$current" = off ] || "$nightlight" off
        fi
        printf '%s\n' "$desired" >"$last_file"
        if [ "$desired" = on ]; then
          echo "$phase ''${elev}° ''${temp}K: Night Shift on at strength $strength"
        else
          echo "$phase ''${elev}° ''${temp}K: Night Shift off"
        fi
      '';
  };
}
