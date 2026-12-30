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

        read_state() {
          if [ -r "$STATE_FILE" ]; then
            cat "$STATE_FILE"
          else
            echo "auto"
          fi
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
            gamma="''${3:-$(current_gamma)}"
            printf 'manual %s %s\n' "$target" "$gamma" > "$STATE_FILE"
            apply_ctm "$target" "$gamma" 1
            notify "Night Light · Manual" "''${target}K · ''${gamma}% gamma"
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
            temp=$(current_temp)
            printf 'manual %s %s\n' "$temp" "$target_g" > "$STATE_FILE"
            apply_ctm "$temp" "$target_g" 1
            notify "Night Light · Gamma" "''${temp}K · ''${target_g}% gamma"
            ;;
          step)
            wait_for_hyprsunset || exit 1
            delta="''${2:?delta required}"
            temp=$(current_temp)
            gamma=$(current_gamma)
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
            echo "Usage: nightlight {sync|auto|off|set <kelvin> [gamma]|gamma <percent>|step <+/-delta>|status}" >&2
            exit 1
            ;;
        esac
      '';
  };
}
