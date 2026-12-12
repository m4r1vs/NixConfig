{
  config,
  lib,
  pkgs,
  helpers,
  systemArgs,
  ...
}: let
  # Syncs external monitor brightness with laptop backlight / brightness keys:
  #   - LG 27GM950B-B (hybrid HDR/SDR):
  #       * SDR mode: 0..100% -> DDC/CI hardware brightness 0..100
  #       * HDR mode:
  #           - upper 50% (50..100%) -> software sdr_max_luminance (80..380 nits), DDC/CI = 100
  #           - lower 50% (0..49%)   -> sdr_max_luminance = 80 nits, DDC/CI = 0..98
  #   - Additional SDR monitors from programs.configured.hyprland.externalBrightnessSync:
  #       * 0..100% -> DDC/CI hardware brightness 0..100 (VCP 0x10)
  hmCfg = config.home-manager.users.${systemArgs.username} or {};
  extSyncCfg = hmCfg.programs.configured.hyprland.externalBrightnessSync or {};
  sdrMonitorsJson = builtins.toJSON (extSyncCfg.sdrMonitors or []);
  syncAllExternalJson = lib.boolToString (extSyncCfg.syncAllExternal or false);
  lg = helpers.lgUltragear;
  lgMonitorDesc = lg.description;
  hdrMode = lg.modes.hdr;
  hdrLuaBase = lg.luaFieldsWithoutSdrMax;
  hdrDualLuaBase = lg.luaFieldsDualModeWithoutSdrMax;
  dualModeFallback = lg.dualMode.mode;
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

        runtime_dir="''${XDG_RUNTIME_DIR:-/tmp}"
        target_file="$runtime_dir/external-brightness-target"
        force_file="$runtime_dir/external-brightness-force"
        lock_file="$runtime_dir/external-brightness-sync.lock"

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
        # Desktop hosts have no /sys/class/backlight; reuse the last requested target
        # (from adjust-brightness) so HDR/SDR toggles and hotplugs re-apply it.
        if [ -z "$target" ] && [ -r "$target_file" ]; then
          read -r target < "$target_file" 2>/dev/null || target=""
        fi

        if ! [[ "$target" =~ ^[0-9]+$ ]]; then
          exit 0
        fi
        if [ "$target" -gt 100 ]; then
          target=100
        fi

        printf '%s\n' "$target" > "$target_file"
        if [ "$force" = true ]; then
          : > "$force_file"
        fi

        # Coalesce rapid brightness steps: if a sync worker is already running,
        # it will pick up the updated target_file on its next iteration.
        exec 9>"$lock_file"
        flock -n 9 || exit 0

        ensure_hypr_env

        ${helpers.ddcI2cBus}

        set_ddc_brightness() {
          local connector="$1"
          local value="$2"
          local force_write="$3"
          local ddc_state_file="$runtime_dir/external-brightness-ddc-''${connector}"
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
            else
              invalidate_i2c_bus "$connector"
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

          monitors_info=$(
            hyprctl monitors -j 2>/dev/null \
              | jq -r \
                  --arg desc "${lgMonitorDesc}" \
                  --argjson sdr_monitors ${lib.escapeShellArg sdrMonitorsJson} \
                  --argjson sync_all ${syncAllExternalJson} \
                  '
                  .[]
                  | select(.disabled | not)
                  | (.description == $desc) as $is_lg
                  | ((.description as $d | $sdr_monitors | index($d)) != null) as $is_configured_sdr
                  | ($sync_all and ((.name | test("^(eDP|Virtual|HEADLESS)-")) | not)) as $is_auto_sdr
                  | select($is_lg or $is_configured_sdr or $is_auto_sdr)
                  | if $is_lg then
                      ${lg.jqDualModeVars}
                      | "lg\t\(.name)\t\(.colorManagementPreset // "srgb")\t\(.transform // 0)\t\(.sdrMaxLuminance // 80)\t\($is_dual_mode)\t\($dual_mode)"
                    else
                      "sdr\t\(.name)\t\(.colorManagementPreset // "srgb")\t0\t0\t0\t-"
                    end
                ' \
              || true
          )
          [ -n "$monitors_info" ] || break

          while IFS=$'\t' read -r kind connector preset transform cur_sdr_max is_dual_mode dual_mode; do
            [ -n "$connector" ] || continue
            if [ "$kind" = "lg" ]; then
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
                    if [ "$is_dual_mode" = "1" ]; then
                      active_lua_base='${hdrDualLuaBase}'
                      active_mode="$dual_mode"
                      [ "$active_mode" != "-" ] || active_mode="${dualModeFallback}"
                    else
                      active_lua_base='${hdrLuaBase}'
                      active_mode="${hdrMode}"
                    fi
                    lua_cmd=$(printf 'hl.monitor({ %s, mode = "%s", cm = "%s", transform = %d, sdr_max_luminance = %d })' \
                      "$active_lua_base" "$active_mode" "$preset" "$transform" "$sdr_max")
                    hyprctl eval "$lua_cmd" >/dev/null 2>&1 || true
                  fi

                  set_ddc_brightness "$connector" "$hw_target" "$force_this"
                  ;;
                *)
                  set_ddc_brightness "$connector" "$current_target" "$force_this"
                  ;;
              esac
            else
              set_ddc_brightness "$connector" "$current_target" "$force_this"
            fi
          done <<< "$monitors_info"
        done
      '';
  };
}
