{
  pkgs,
  helpers,
  ...
}: let
  # LG 27GM950B-B (external display synced with laptop backlight:
  #   - SDR mode: 0..100% -> DDC/CI hardware brightness 0..100
  #   - HDR mode (hybrid):
  #       * upper 50% (50..100%) -> software sdr_max_luminance (80..380 nits), DDC/CI = 100
  #       * lower 50% (0..49%)   -> sdr_max_luminance = 80 nits, DDC/CI = 0..98)
  lg = helpers.lgUltragear;
  lgMonitorDesc = lg.description;
  hdrMode = lg.modes.hdr;
  hdrLuaBase = lg.luaFieldsWithoutSdrMax;
  hdrSdrMin = lg.hdrSdrMinMaxLuminance;
  hdrSdrMax = lg.settings.sdr_max_luminance;
in {
  sync-external-brightness = helpers.mkScript {
    name = "sync-external-brightness";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.ddcutil
      pkgs.hyprland
      pkgs.jq
      pkgs.util-linux
    ];
    text =
      # bash
      ''
        ${helpers.hyprEnv}
        debounce=false
        force=false
        while [ $# -gt 0 ]; do
          case "$1" in
            --debounce)
              debounce=true
              shift
              ;;
            --force)
              force=true
              shift
              ;;
            *)
              break
              ;;
          esac
        done

        target="''${1:-}"
        if [ -z "$target" ]; then
          for dev in /sys/class/backlight/*; do
            if [ -r "$dev/brightness" ] && [ -r "$dev/max_brightness" ]; then
              read -r cur < "$dev/brightness" || exit 0
              read -r max < "$dev/max_brightness" || exit 0
              if [[ "$cur" =~ ^[0-9]+$ ]] && [[ "$max" =~ ^[0-9]+$ ]] && [ "$max" -gt 0 ]; then
                target=$((100 * cur / max))
              fi
              break
            fi
          done
        fi

        if ! [[ "$target" =~ ^[0-9]+$ ]]; then
          exit 0
        fi
        if [ "$target" -gt 100 ]; then
          target=100
        fi

        runtime_dir="''${XDG_RUNTIME_DIR:-/tmp}"
        target_file="$runtime_dir/external-brightness-target"
        ddc_state_file="$runtime_dir/external-brightness-ddc"
        force_file="$runtime_dir/external-brightness-force"
        lock_file="$runtime_dir/external-brightness-sync.lock"

        printf '%s\n' "$target" > "$target_file"
        if [ "$force" = true ]; then
          : > "$force_file"
        fi

        # Coalesce rapid brightness steps: if a sync worker is already running,
        # it will pick up the updated target_file on its next iteration.
        exec 9>"$lock_file"
        flock -n 9 || exit 0

        ensure_hypr_env

        find_i2c_bus() {
          local connector="$1"
          local candidate i2c_dev candidate_bus
          # DisplayPort exposes its AUX DDC/CI bus directly under card*-DP-*/i2c-*;
          # HDMI/DVI fall back to the card*-*/ddc symlink.
          for candidate in /sys/class/drm/card*-"''${connector}"/i2c-* /sys/class/drm/card*-"''${connector}"/ddc; do
            [ -e "$candidate" ] || continue
            i2c_dev=$(basename "$(readlink -f "$candidate")")
            candidate_bus="''${i2c_dev#i2c-}"
            if [[ "$candidate_bus" =~ ^[0-9]+$ ]] && [ -w "/dev/i2c-$candidate_bus" ]; then
              printf '%s\n' "$candidate_bus"
              return 0
            fi
          done
          return 1
        }

        set_ddc_brightness() {
          local connector="$1"
          local value="$2"
          local force_write="$3"
          local last_ddc=""
          if [ "$force_write" != true ] && [ -r "$ddc_state_file" ]; then
            read -r last_ddc < "$ddc_state_file" 2>/dev/null || true
            if [ "$last_ddc" = "$value" ]; then
              return 0
            fi
          fi
          local bus
          bus=$(find_i2c_bus "$connector" || true)
          if [ -n "$bus" ]; then
            if ddcutil --bus "$bus" --noverify --sleep-multiplier .4 setvcp 10 "$value" >/dev/null 2>&1; then
              printf '%s\n' "$value" > "$ddc_state_file"
            fi
          fi
        }

        last_applied=""
        first=true
        while true; do
          if [ "$debounce" = true ] || [ "$first" = false ]; then
            sleep 0.15
          fi
          first=false

          force_this=false
          if [ -e "$force_file" ]; then
            rm -f "$force_file"
            force_this=true
          fi

          read -r current_target < "$target_file" 2>/dev/null || break
          if ! [[ "$current_target" =~ ^[0-9]+$ ]]; then
            break
          fi
          if [ "$force_this" != true ] && [ "$current_target" = "$last_applied" ]; then
            break
          fi
          last_applied="$current_target"

          monitor_info=$(
            hyprctl monitors -j 2>/dev/null \
              | jq -r --arg desc "${lgMonitorDesc}" '
                  [.[] | select(.description == $desc and (.disabled | not))]
                  | if length > 0 then
                      "\(.[0].name)\t\(.[0].colorManagementPreset // "srgb")\t\(.[0].transform // 0)\t\(.[0].sdrMaxLuminance // 80)"
                    else empty end
                ' \
              || true
          )
          [ -n "$monitor_info" ] || break

          IFS=$'\t' read -r connector preset transform cur_sdr_max <<< "$monitor_info"
          case "$preset" in
            hdr | hdredid)
              if [ "$current_target" -ge 50 ]; then
                hw_target=100
                sdr_max=$(( ${toString hdrSdrMin} + ((current_target - 50) * (${toString hdrSdrMax} - ${toString hdrSdrMin}) + 25) / 50 ))
              else
                hw_target=$(( current_target * 2 ))
                sdr_max=${toString hdrSdrMin}
              fi

              if [ "$force_this" = true ] || [ "$cur_sdr_max" != "$sdr_max" ]; then
                lua_cmd=$(printf 'hl.monitor({ %s, mode = "%s", cm = "%s", transform = %d, sdr_max_luminance = %d })' \
                  '${hdrLuaBase}' "${hdrMode}" "$preset" "$transform" "$sdr_max")
                hyprctl eval "$lua_cmd" >/dev/null 2>&1 || true
              fi

              set_ddc_brightness "$connector" "$hw_target" "$force_this"
              ;;
            *)
              set_ddc_brightness "$connector" "$current_target" "$force_this"
              ;;
          esac
        done
      '';
  };
}
