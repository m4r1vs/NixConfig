{
  pkgs,
  config,
  systemArgs,
  scripts,
  helpers,
  ...
}: let
  cfg = config.home-manager.users.${systemArgs.username}.services.configured.hyprsunset;
in {
  nightlight = helpers.mkScript {
    name = "nightlight";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.hyprland
      pkgs.jq
      pkgs.python3
    ];
    text =
      # bash
      ''
        STATE_FILE="''${XDG_RUNTIME_DIR:-/tmp}/nightlight-state"

        DAY_TEMP="${toString cfg.dayTemperature}"
        NIGHT_TEMP="${toString cfg.nightTemperature}"
        HDR_SCALE="${toString cfg.hdrScale}"

        # ensure_hypr_env lets hyprctl find the compositor when invoked from a
        # systemd timer or sleep hook. A missing instance does not make it fail;
        # callers handle that via wait_for_hyprsunset
        ${helpers.hyprEnv}

        wait_for_hyprsunset() {
          local tries=0
          while [ "$tries" -lt 20 ]; do
            if hyprctl hyprsunset temperature >/dev/null 2>&1; then
              return 0
            fi
            tries=$((tries + 1))
            sleep 0.15
          done
          return 1
        }

        # Defines solar_target (the curve is shared with the macOS night-shift-sync)
        ${helpers.solarTarget}

        # Prints "<rise_min> <set_min> <k_00:00> <k_00:15> ... <k_23:45>" using the exact solar_target ramp
        solar_curve() {
          python3 - "${toString cfg.latitude}" "${toString cfg.longitude}" "${toString cfg.dayTemperature}" "${toString cfg.nightTemperature}" "${toString cfg.minElevation}" "${toString cfg.maxElevation}" <<'PY'
        import datetime, math, sys

        lat = float(sys.argv[1])
        lng = float(sys.argv[2])
        day_temp = int(sys.argv[3])
        night_temp = int(sys.argv[4])
        min_elev = float(sys.argv[5])
        max_elev = float(sys.argv[6])
        lat_r = math.radians(lat)


        def solar_at(dt_utc):
            doy = dt_utc.timetuple().tm_yday
            frac_hour = dt_utc.hour + dt_utc.minute / 60.0 + dt_utc.second / 3600.0
            gamma_yr = 2.0 * math.pi / 365.0 * (doy - 1 + (frac_hour - 12.0) / 24.0)

            eqtime = 229.18 * (
                0.000075
                + 0.001868 * math.cos(gamma_yr)
                - 0.032077 * math.sin(gamma_yr)
                - 0.014615 * math.cos(2 * gamma_yr)
                - 0.040849 * math.sin(2 * gamma_yr)
            )
            decl = (
                0.006918
                - 0.399912 * math.cos(gamma_yr)
                + 0.070257 * math.sin(gamma_yr)
                - 0.006758 * math.cos(2 * gamma_yr)
                + 0.000907 * math.sin(2 * gamma_yr)
                - 0.002697 * math.cos(3 * gamma_yr)
                + 0.00148 * math.sin(3 * gamma_yr)
            )

            tst = (frac_hour * 60.0 + eqtime + 4.0 * lng) % 1440.0
            ha = math.radians(tst / 4.0 - 180.0)
            sin_elev = math.sin(lat_r) * math.sin(decl) + math.cos(lat_r) * math.cos(decl) * math.cos(ha)
            elev = math.degrees(math.asin(max(-1.0, min(1.0, sin_elev))))

            if elev >= max_elev:
                t = 0.0
            elif elev <= min_elev:
                t = 1.0
            else:
                linear = (max_elev - elev) / (max_elev - min_elev)
                t = 0.5 * (1.0 - math.cos(math.pi * linear))

            raw_temp = day_temp - t * (day_temp - night_temp)
            temp = int(round(raw_temp / 50.0) * 50)
            temp = max(2000, min(day_temp, temp))
            return elev, temp


        local_now = datetime.datetime.now().astimezone()
        midnight = local_now.replace(hour=0, minute=0, second=0, microsecond=0)
        midnight_ts = midnight.timestamp()

        rise_min = 360
        set_min = 1080
        prev_elev = None
        horizon = -0.833
        for m in range(1440):
            dt_utc = datetime.datetime.fromtimestamp(midnight_ts + m * 60, tz=datetime.timezone.utc)
            elev, _ = solar_at(dt_utc)
            if prev_elev is not None:
                if prev_elev < horizon <= elev:
                    rise_min = m
                elif prev_elev >= horizon > elev:
                    set_min = m
            prev_elev = elev

        kelvins = []
        for i in range(96):
            dt_utc = datetime.datetime.fromtimestamp(midnight_ts + i * 15 * 60, tz=datetime.timezone.utc)
            _, temp = solar_at(dt_utc)
            kelvins.append(temp)

        print(rise_min, set_min, *kelvins)
        PY
        }

        read_state() {
          if [ -r "$STATE_FILE" ]; then
            cat "$STATE_FILE"
          else
            echo "auto"
          fi
        }

        # Committed temperature and gamma from STATE_FILE (unaffected by transient `try` previews)
        committed_ctm() {
          local state mode val1 val2 s_temp s_gamma
          state=$(read_state)
          read -r mode val1 val2 <<<"$state"
          case "$mode" in
            off)
              printf '%s %s\n' "$DAY_TEMP" 100
              ;;
            manual)
              printf '%s %s\n' "''${val1:-$NIGHT_TEMP}" "''${val2:-100}"
              ;;
            *)
              read -r s_temp s_gamma _ _ <<<"$(solar_target)"
              printf '%s %s\n' "$s_temp" "$s_gamma"
              ;;
          esac
        }

        # Hyprland forwards hyprsunset's CTM directly to KMS without PQ
        # linearization; in ST.2084 PQ + BT.2020 space the same diagonal
        # matrix is ~4x stronger perceptually. Sync per-output scales into our
        # patched hyprsunset so HDR outputs get HDR_SCALE while SDR outputs
        # keep full 1.0 warmth simultaneously.
        sync_output_scales() {
          local name preset scale
          while IFS=$'\t' read -r name preset; do
            [ -n "$name" ] || continue
            case "$preset" in
              hdr | hdredid) scale="$HDR_SCALE" ;;
              *) scale="1" ;;
            esac
            hyprctl hyprsunset output-scale "$name" "$scale" >/dev/null 2>&1 || true
          done < <(
            hyprctl monitors -j 2>/dev/null \
              | jq -r '.[] | select(.disabled | not) | "\(.name)\t\(.colorManagementPreset // "srgb")"' \
              || true
          )
        }

        current_gamma() {
          local g
          # `|| true` inside: under pipefail a failing hyprctl would otherwise
          # trigger the `|| echo 100` after python already printed 100
          g=$({ hyprctl hyprsunset gamma 2>/dev/null || true; } | python3 -c 'import re,sys; m=re.search(r"([0-9]+(?:\.[0-9]+)?)", sys.stdin.read()); print(int(round(float(m.group(1)))) if m else 100)' 2>/dev/null || echo 100)
          echo "$g"
        }

        current_temp() {
          local ident raw t
          ident=$(hyprctl hyprsunset identity get 2>/dev/null || true)
          if [ "''${ident,,}" = "true" ]; then
            echo "$DAY_TEMP"
            return 0
          fi
          raw=$(hyprctl hyprsunset temperature 2>/dev/null || true)
          if [[ "''${raw,,}" == *identity* ]]; then
            echo "$DAY_TEMP"
            return 0
          fi
          t=$(python3 -c 'import re,sys; m=re.search(r"([0-9]+)", sys.argv[2]); print(int(m.group(1)) if m else sys.argv[1])' "$DAY_TEMP" "$raw" 2>/dev/null || echo "$DAY_TEMP")
          echo "$t"
        }

        apply_ctm() {
          local temp="$1"
          local gamma="$2"
          local force="''${3:-0}"
          local target_temp="$temp"
          if [ "$target_temp" -ge "$DAY_TEMP" ]; then
            target_temp="$DAY_TEMP"
          fi

          sync_output_scales

          local cur_t="" cur_g=""
          if [ "$force" != "1" ]; then
            cur_t=$(current_temp)
            cur_g=$(current_gamma)
            if [ "$cur_t" = "$target_temp" ] && [ "$cur_g" = "$gamma" ]; then
              return 0
            fi
          fi

          local reset_identity=0
          if [ "$force" = "1" ] || [ "$cur_t" != "$target_temp" ]; then
            if [ "$target_temp" -ge "$DAY_TEMP" ]; then
              hyprctl hyprsunset identity >/dev/null
              reset_identity=1
            else
              hyprctl hyprsunset temperature "$target_temp" >/dev/null
            fi
          fi

          if [ "$force" = "1" ] || [ "$cur_g" != "$gamma" ] || { [ "$reset_identity" = "1" ] && [ "$gamma" -lt 100 ]; }; then
            if [ "$reset_identity" != "1" ] || [ "$gamma" -lt 100 ]; then
              hyprctl hyprsunset gamma "$gamma" >/dev/null
            fi
          fi
        }

        notify() {
          ${scripts.nixos-notify} -u low -n nix-mascot-with-lantern -e -t 2400 -h string:synchronous:nightlight "$1" "$2"
        }

        ensure_hypr_env

        cmd="''${1:-status}"
        case "$cmd" in
          sync)
            wait_for_hyprsunset || exit 0
            state=$(read_state)
            read -r mode val1 val2 <<<"$state"
            case "$mode" in
              off)
                apply_ctm "$DAY_TEMP" 100
                ;;
              manual)
                apply_ctm "''${val1:-$NIGHT_TEMP}" "''${val2:-100}"
                ;;
              *)
                read -r s_temp s_gamma _ _ <<<"$(solar_target)"
                apply_ctm "$s_temp" "$s_gamma"
                ;;
            esac
            ;;
          auto)
            wait_for_hyprsunset || exit 1
            printf 'auto\n' > "$STATE_FILE"
            read -r s_temp s_gamma _ s_phase <<<"$(solar_target)"
            apply_ctm "$s_temp" "$s_gamma" 1
            if [ "$s_temp" -ge "$DAY_TEMP" ]; then
              notify "Night Light · Auto" "''${s_phase} (Identity · ''${DAY_TEMP}K)"
            else
              notify "Night Light · Auto" "''${s_phase} (''${s_temp}K · ''${s_gamma}% gamma)"
            fi
            ;;
          off)
            wait_for_hyprsunset || exit 1
            printf 'off\n' > "$STATE_FILE"
            apply_ctm "$DAY_TEMP" 100 1
            notify "Night Light · Off" "Identity (''${DAY_TEMP}K)"
            ;;
          set)
            wait_for_hyprsunset || exit 1
            target="''${2:?temperature required}"
            # Strip trailing K/k if entered manually
            target="''${target%[Kk]}"
            if ! [[ "$target" =~ ^[0-9]+$ ]]; then
              notify "Night Light" "Invalid temperature: ''${2}"
              exit 1
            fi
            if [ "$target" -lt 1500 ]; then target=1500; fi
            if [ "$target" -gt 6500 ]; then target=6500; fi
            if [ -n "''${3:-}" ]; then
              gamma="$3"
            else
              read -r _ gamma <<<"$(committed_ctm)"
            fi
            printf 'manual %s %s\n' "$target" "$gamma" > "$STATE_FILE"
            apply_ctm "$target" "$gamma" 1
            notify "Night Light · Manual" "''${target}K · ''${gamma}% gamma"
            ;;
          try)
            wait_for_hyprsunset || exit 1
            target="''${2:?temperature required}"
            target="''${target%[Kk]}"
            if ! [[ "$target" =~ ^[0-9]+$ ]]; then
              exit 1
            fi
            if [ "$target" -lt 1500 ]; then target=1500; fi
            if [ "$target" -gt "$DAY_TEMP" ]; then target="$DAY_TEMP"; fi
            if [ -n "''${3:-}" ]; then
              gamma="''${3%\%}"
            else
              read -r _ gamma <<<"$(committed_ctm)"
            fi
            if ! [[ "$gamma" =~ ^[0-9]+$ ]]; then
              exit 1
            fi
            if [ "$gamma" -lt 40 ]; then gamma=40; fi
            if [ "$gamma" -gt 100 ]; then gamma=100; fi
            apply_ctm "$target" "$gamma" 1
            ;;
          curve)
            solar_curve
            ;;
          gamma)
            wait_for_hyprsunset || exit 1
            target_g="''${2:?gamma percent required}"
            target_g="''${target_g%\%}"
            if ! [[ "$target_g" =~ ^[0-9]+$ ]]; then
              notify "Night Light" "Invalid gamma: ''${2}"
              exit 1
            fi
            if [ "$target_g" -lt 40 ]; then target_g=40; fi
            if [ "$target_g" -gt 100 ]; then target_g=100; fi
            read -r temp _ <<<"$(committed_ctm)"
            printf 'manual %s %s\n' "$temp" "$target_g" > "$STATE_FILE"
            apply_ctm "$temp" "$target_g" 1
            notify "Night Light · Gamma" "''${temp}K · ''${target_g}% gamma"
            ;;
          step)
            wait_for_hyprsunset || exit 1
            delta="''${2:?delta required}"
            read -r temp gamma <<<"$(committed_ctm)"
            next=$((temp + delta))
            if [ "$next" -lt 1500 ]; then next=1500; fi
            if [ "$next" -gt "$DAY_TEMP" ]; then next="$DAY_TEMP"; fi
            printf 'manual %s %s\n' "$next" "$gamma" > "$STATE_FILE"
            apply_ctm "$next" "$gamma" 1
            notify "Night Light · Manual" "''${next}K · ''${gamma}% gamma"
            ;;
          status)
            # Else the values below would be numbers from the text of an error
            if ! hyprctl hyprsunset temperature >/dev/null 2>&1; then
              echo "nightlight: hyprsunset does not answer" >&2
              exit 1
            fi
            state=$(read_state)
            read -r mode _ _ <<<"$state"
            read -r s_temp s_gamma s_elev s_phase <<<"$(solar_target)"
            cur_t=$(current_temp)
            cur_g=$(current_gamma)
            printf '%s %s %s %s %s %s %s\n' "$mode" "$cur_t" "$cur_g" "$s_temp" "$s_gamma" "$s_elev" "$s_phase"
            ;;
          *)
            echo "Usage: nightlight {sync|auto|off|set <kelvin> [gamma]|try <kelvin> [gamma]|curve|gamma <percent>|step <+/-delta>|status}" >&2
            exit 1
            ;;
        esac
      '';
  };
}
