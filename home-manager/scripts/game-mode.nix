{
  pkgs,
  lib,
  config,
  systemArgs,
  scripts,
  helpers,
  host,
  ...
}: let
  hmCfg = config.home-manager.users.${systemArgs.username} or {};
  hasHyprsunset = hmCfg.services.configured.hyprsunset.enable or false;
  gameModeCfg = hmCfg.programs.configured.hyprland.gameMode or {};
  launchSteamDefault = gameModeCfg.launchSteamBigPicture or true;
  lgDualModeEnabled = gameModeCfg.lgDualMode or true;
  fpsOverlayEnabled = gameModeCfg.fpsOverlay or true;
  hasWhisperStt = config.configured.whisperStt.enable or false;
  whisperSttPort = config.configured.whisperStt.port or 52625;
  lg = helpers.lgUltragear;
  steamBin = lib.optionalString (config.programs.steam.enable or false) "${config.programs.steam.package}/bin/steam";
in {
  game-mode = helpers.mkScript {
    name = "game-mode";
    runtimeInputs =
      [
        pkgs.coreutils
        pkgs.hyprland
        pkgs.jq
        pkgs.procps
        pkgs.swaynotificationcenter
        pkgs.systemd
        pkgs.util-linux
      ]
      ++ lib.optionals lgDualModeEnabled [
        pkgs.ddcutil
      ]
      ++ lib.optionals hasWhisperStt [
        pkgs.curl
      ];
    text =
      # bash
      ''
        RUNTIME_DIR="''${XDG_RUNTIME_DIR:-}"
        if [ -z "$RUNTIME_DIR" ]; then
          uid=$(id -u)
          if [ -d "/run/user/$uid" ]; then
            RUNTIME_DIR="/run/user/$uid"
          else
            RUNTIME_DIR="/tmp"
          fi
        fi
        STATE_DIR="$RUNTIME_DIR/hypr-game-mode"
        LOCK_FILE="$RUNTIME_DIR/hypr-game-mode.lock"

        ${helpers.hyprEnv}
        ${lib.optionalString lgDualModeEnabled helpers.ddcI2cBus}

        LOCK_HELD=0
        acquire_lock() {
          if [ "$LOCK_HELD" -eq 1 ]; then
            return 0
          fi
          exec 9>"$LOCK_FILE"
          flock 9
          LOCK_HELD=1
        }

        refresh_waybar() {
          ${helpers.waybarSignal "RTMIN+12"}
        }

        ${lib.optionalString fpsOverlayEnabled ''
          write_mangohud_config() {
            local mode="$1"
            local cfg_dir="''${XDG_CONFIG_HOME:-$HOME/.config}/MangoHud"
            local cfg_file="$cfg_dir/MangoHud.conf"
            local tmp
            mkdir -p "$cfg_dir"
            tmp=$(mktemp "$cfg_dir/MangoHud.conf.XXXXXX")
            {
              printf 'fps_only\n'
              printf 'position=top-right\n'
              printf 'font_size=24\n'
              printf 'background_alpha=0.25\n'
              printf 'round_corners=6\n'
              if [ "$mode" != "on" ]; then
                printf 'no_display\n'
              fi
            } >"$tmp"
            chmod 0644 "$tmp"
            mv -f "$tmp" "$cfg_file"
          }
        ''}

        ${lib.optionalString lgDualModeEnabled ''
          query_lg_monitor() {
            hyprctl monitors -j 2>/dev/null \
              | jq -r --arg desc "${lg.description}" '
                  [.[] | select(.description == $desc and (.disabled | not))]
                  | if length > 0 then
                      .[0]
                      | ${lg.jqDualModeVars}
                      | "\(.name)\t\(.colorManagementPreset // "srgb")\t\(.transform // 0)\t\(.sdrMaxLuminance // ${toString lg.settings.sdr_max_luminance})\t\($has5k)\t\($dual_mode)"
                    else empty end
                ' \
              || true
          }

          set_lg_dual_mode_vcp() {
            local connector="$1"
            local value="$2"
            local bus
            bus=$(find_i2c_bus "$connector" || true)
            if [ -n "$bus" ] && ddcutil --bus "$bus" --permit-unknown-feature --noverify --sleep-multiplier .4 setvcp "${lg.dualMode.vcpFeature}" "$value" >/dev/null 2>&1; then
              return 0
            fi
            invalidate_i2c_bus "$connector"
            bus=$(find_i2c_bus "$connector" || true)
            if [ -n "$bus" ] && ddcutil --bus "$bus" --permit-unknown-feature --noverify --sleep-multiplier .4 setvcp "${lg.dualMode.vcpFeature}" "$value" >/dev/null 2>&1; then
              return 0
            fi
            return 1
          }

          wait_lg_mode() {
            local target="$1"
            local i info has_5k dual_mode
            for ((i = 0; i < 50; i++)); do
              sleep 0.3
              info=$(query_lg_monitor)
              [ -n "$info" ] || continue
              IFS=$'\t' read -r _ _ _ _ has_5k dual_mode <<< "$info"
              if [ "$target" = "dual" ] && [ "$has_5k" = "0" ] && [ "$dual_mode" != "-" ]; then
                printf '%s\n' "$info"
                return 0
              elif [ "$target" = "native" ] && [ "$has_5k" = "1" ]; then
                printf '%s\n' "$info"
                return 0
              fi
            done
            return 1
          }

          apply_lg_dual_mode() {
            local mode_str="$1"
            local preset="$2"
            local transform="$3"
            local sdr_max="$4"
            local lua_cmd
            case "$preset" in
              hdr | hdredid)
                lua_cmd=$(printf 'hl.monitor({ %s, mode = "%s", cm = "%s", transform = %d, sdr_max_luminance = %d })' \
                  '${lg.luaFieldsDualModeWithoutSdrMax}' "$mode_str" "$preset" "$transform" "$sdr_max")
                ;;
              dp3 | dcip3)
                lua_cmd=$(printf 'hl.monitor({ %s, mode = "%s", cm = "dp3", transform = %d })' \
                  '${lg.luaFieldsDualMode}' "$mode_str" "$transform")
                ;;
              *)
                lua_cmd=$(printf 'hl.monitor({ %s, mode = "%s", cm = "srgb", transform = %d })' \
                  '${lg.luaFieldsDualMode}' "$mode_str" "$transform")
                ;;
            esac
            hyprctl eval "$lua_cmd" >/dev/null 2>&1 || true
          }

          enable_lg_dual_mode() {
            local info connector preset transform sdr_max has_5k dual_mode waited
            info=$(query_lg_monitor)
            [ -n "$info" ] || return 1

            IFS=$'\t' read -r connector preset transform sdr_max has_5k dual_mode <<< "$info"
            printf '%s\n' "$preset" > "$STATE_DIR/prev-lg-cm"
            printf '%s\n' "$transform" > "$STATE_DIR/prev-lg-transform"
            printf '%s\n' "$sdr_max" > "$STATE_DIR/prev-lg-sdr-max"

            if [ "$has_5k" != "0" ] || [ "$dual_mode" = "-" ]; then
              if set_lg_dual_mode_vcp "$connector" "${lg.dualMode.vcpOn}"; then
                waited=$(wait_lg_mode dual || true)
                if [ -n "$waited" ]; then
                  IFS=$'\t' read -r _ _ _ _ has_5k dual_mode <<< "$waited"
                fi
              fi
            fi

            if [ "$has_5k" = "0" ] && [ "$dual_mode" != "-" ]; then
              apply_lg_dual_mode "$dual_mode" "$preset" "$transform" "$sdr_max"
              return 0
            fi
            return 1
          }

          disable_lg_dual_mode() {
            local info connector has_5k
            info=$(query_lg_monitor)
            [ -n "$info" ] || return 0

            IFS=$'\t' read -r connector _ _ _ has_5k _ <<< "$info"
            if [ "$has_5k" != "1" ]; then
              if set_lg_dual_mode_vcp "$connector" "${lg.dualMode.vcpOff}"; then
                wait_lg_mode native >/dev/null || true
              fi
            fi
          }

          restore_lg_native_settings() {
            local prev_cm="srgb" prev_transform="0" prev_sdr_max="${toString lg.settings.sdr_max_luminance}"
            [ -r "$STATE_DIR/prev-lg-cm" ] && prev_cm=$(<"$STATE_DIR/prev-lg-cm")
            [ -r "$STATE_DIR/prev-lg-transform" ] && prev_transform=$(<"$STATE_DIR/prev-lg-transform")
            [ -r "$STATE_DIR/prev-lg-sdr-max" ] && prev_sdr_max=$(<"$STATE_DIR/prev-lg-sdr-max")

            if [ "$prev_cm" = "srgb" ] && [ "$prev_transform" = "0" ]; then
              return 0
            fi

            local info has_5k lua_cmd
            info=$(query_lg_monitor)
            [ -n "$info" ] || return 0
            IFS=$'\t' read -r _ _ _ _ has_5k _ <<< "$info"
            [ "$has_5k" = "1" ] || return 0

            case "$prev_cm" in
              hdr | hdredid)
                lua_cmd=$(printf 'hl.config({ render = { use_fp16 = 2 } }); hl.monitor({ %s, mode = "%s", cm = "%s", transform = %d, sdr_max_luminance = %d })' \
                  '${lg.luaFieldsWithoutSdrMax}' "${lg.modes.hdr}" "$prev_cm" "$prev_transform" "$prev_sdr_max")
                ;;
              dp3 | dcip3)
                lua_cmd=$(printf 'hl.monitor({ %s, mode = "%s", cm = "dp3", transform = %d })' \
                  '${lg.luaFields}' "${lg.modes.sdr}" "$prev_transform")
                ;;
              *)
                lua_cmd=$(printf 'hl.monitor({ %s, mode = "%s", cm = "srgb", transform = %d })' \
                  '${lg.luaFields}' "${lg.modes.sdr}" "$prev_transform")
                ;;
            esac
            hyprctl eval "$lua_cmd" >/dev/null 2>&1 || true
          }
        ''}

        launch_steam_big_picture() {
          local steam_bin="${steamBin}"
          if [ -z "$steam_bin" ] || [ ! -x "$steam_bin" ]; then
            steam_bin=$(command -v steam 2>/dev/null || true)
          fi
          if [ -z "$steam_bin" ]; then
            return 0
          fi

          local steam_arg="-gamepadui"
          if pgrep -x steam >/dev/null 2>&1; then
            steam_arg="steam://open/bigpicture"
          fi

          ensure_hypr_env
          if [ -n "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ] && \
            hyprctl dispatch "hl.dsp.exec_cmd(\"$steam_bin $steam_arg\")" >/dev/null 2>&1; then
            return 0
          fi
          "$steam_bin" "$steam_arg" </dev/null >/dev/null 2>&1 9>&- &
        }

        cmd_on() {
          local source="manual"
          local launch_steam="${
          if launchSteamDefault
          then "1"
          else "0"
        }"

          while [ "$#" -gt 0 ]; do
            case "$1" in
              --source)
                source="''${2:?--source requires manual or auto}"
                shift 2
                ;;
              --launch-steam)
                launch_steam="1"
                shift
                ;;
              --no-launch-steam)
                launch_steam="0"
                shift
                ;;
              *)
                echo "Unknown option for on: $1" >&2
                exit 1
                ;;
            esac
          done

          acquire_lock

          if [ -f "$STATE_DIR/active" ]; then
            local cur_source
            cur_source=$(<"$STATE_DIR/active")
            if [ "$source" = "manual" ] && [ "$cur_source" != "manual" ]; then
              printf 'manual\n' > "$STATE_DIR/active"
              refresh_waybar
            fi
            return 0
          fi

          mkdir -p "$STATE_DIR"
          printf '%s\n' "$source" > "$STATE_DIR/active"

          ${lib.optionalString fpsOverlayEnabled ''
          write_mangohud_config on || true
        ''}

          ${lib.optionalString hasWhisperStt ''
          # Reclaim Vulkan Whisper GPU VRAM immediately instead of waiting for idle timeout
          curl -fsS --max-time 2 -X POST "http://127.0.0.1:${toString whisperSttPort}/unload" >/dev/null 2>&1 || true
        ''}

          # Close lock fd 9 in the backgrounded inhibitor so it does not keep
          # hypr-game-mode.lock held after game-mode exits (which deadlocks off/toggle).
          systemd-inhibit \
            --who=Hyprland-GameMode \
            --why="Game mode active" \
            --what=idle:sleep \
            sleep infinity </dev/null >/dev/null 2>&1 9>&- &
          printf '%s\n' "$!" > "$STATE_DIR/inhibit.pid"

          ${lib.optionalString host.hasPowerProfiles ''
          local prev_pm
          prev_pm=$("${scripts.powermode}" query 2>/dev/null || printf 'balanced')
          printf '%s\n' "$prev_pm" > "$STATE_DIR/prev-powermode"
          "${scripts.powermode}" performance >/dev/null 2>&1 || true
        ''}

          ensure_hypr_env
          hyprctl eval 'hl.config({ animations = { enabled = false }, decoration = { rounding = 0, dim_inactive = false, inactive_opacity = 1.0, shadow = { enabled = false }, blur = { enabled = false } }, general = { gaps_in = 0, gaps_out = 0 } })' >/dev/null 2>&1 || true
          # zoomed-out workspace rules override gaps_out; the reload on exit restores them
          hyprctl eval 'if zoomed_out ~= nil then zoomed_out.suspend(true) end' >/dev/null 2>&1 || true

          ${lib.optionalString hasHyprsunset ''
          local nightlight_state="$RUNTIME_DIR/nightlight-state"
          if [ -r "$nightlight_state" ]; then
            cp -f "$nightlight_state" "$STATE_DIR/prev-nightlight"
          else
            printf 'auto\n' > "$STATE_DIR/prev-nightlight"
          fi
          "${scripts.nightlight}" off >/dev/null 2>&1 || true
        ''}

          local notify_body="Visuals minimized, notifications muted, idle inhibited"
          ${lib.optionalString lgDualModeEnabled ''
          if enable_lg_dual_mode; then
            notify_body="$notify_body, 1440p@330Hz"
            "${scripts.sync-xwayland-dpi}" || true
          fi
        ''}
          ${lib.optionalString fpsOverlayEnabled ''
          notify_body="$notify_body, FPS overlay on"
        ''}

          local prev_dnd
          prev_dnd=$(swaync-client --get-dnd 2>/dev/null || printf 'false')
          printf '%s\n' "$prev_dnd" > "$STATE_DIR/prev-dnd"

          "${scripts.nixos-notify}" -u low -n nix-mascot-gaming -e -t 3000 -h string:synchronous:game-mode \
            "Game Mode Enabled" "$notify_body" || true
          swaync-client --dnd-on >/dev/null 2>&1 || true

          refresh_waybar

          if [ "$launch_steam" = "1" ]; then
            launch_steam_big_picture
          fi
        }

        cmd_off() {
          local source="manual"

          while [ "$#" -gt 0 ]; do
            case "$1" in
              --source)
                source="''${2:?--source requires manual or auto}"
                shift 2
                ;;
              *)
                echo "Unknown option for off: $1" >&2
                exit 1
                ;;
            esac
          done

          acquire_lock

          if [ ! -f "$STATE_DIR/active" ]; then
            return 0
          fi

          local cur_source
          cur_source=$(<"$STATE_DIR/active")
          if [ "$source" = "auto" ] && [ "$cur_source" = "manual" ]; then
            return 0
          fi

          ${lib.optionalString fpsOverlayEnabled ''
          write_mangohud_config off || true
        ''}

          if [ -r "$STATE_DIR/inhibit.pid" ]; then
            local inhibit_pid
            inhibit_pid=$(<"$STATE_DIR/inhibit.pid")
            if [ -n "$inhibit_pid" ]; then
              kill "$inhibit_pid" 2>/dev/null || true
            fi
          fi
          pkill -f 'systemd-inhibit --who=Hyprland-GameMode' 2>/dev/null || true

          ensure_hypr_env
          ${lib.optionalString lgDualModeEnabled ''
          disable_lg_dual_mode
        ''}
          hyprctl reload >/dev/null 2>&1 || true
          ${lib.optionalString lgDualModeEnabled ''
          restore_lg_native_settings
          "${scripts.sync-xwayland-dpi}" || true
        ''}

          ${lib.optionalString host.hasPowerProfiles ''
          if [ -r "$STATE_DIR/prev-powermode" ]; then
            local prev_pm
            prev_pm=$(<"$STATE_DIR/prev-powermode")
            case "$prev_pm" in
              performance) "${scripts.powermode}" performance >/dev/null 2>&1 || true ;;
              balanced | auto) "${scripts.powermode}" auto >/dev/null 2>&1 || true ;;
              power-saver | light) "${scripts.powermode}" light >/dev/null 2>&1 || true ;;
              very-light) "${scripts.powermode}" very-light >/dev/null 2>&1 || true ;;
            esac
          fi
        ''}

          ${lib.optionalString hasHyprsunset ''
          if [ -r "$STATE_DIR/prev-nightlight" ]; then
            cp -f "$STATE_DIR/prev-nightlight" "$RUNTIME_DIR/nightlight-state"
          fi
          "${scripts.nightlight}" sync >/dev/null 2>&1 || true
        ''}

          local prev_dnd="false"
          if [ -r "$STATE_DIR/prev-dnd" ]; then
            prev_dnd=$(<"$STATE_DIR/prev-dnd")
          fi
          if [ "$prev_dnd" != "true" ]; then
            swaync-client --dnd-off >/dev/null 2>&1 || true
          fi

          rm -rf "$STATE_DIR"
          refresh_waybar
          "${scripts.nixos-notify}" -u low -n nix-mascot-gaming -e -t 3000 -h string:synchronous:game-mode \
            "Game Mode Disabled" "Desktop settings restored" || true
        }

        cmd_sync_mangohud() {
          ${lib.optionalString fpsOverlayEnabled ''
          if [ -f "$STATE_DIR/active" ]; then
            write_mangohud_config on
          else
            write_mangohud_config off
          fi
        ''}
          return 0
        }

        cmd_waybar() {
          if [ -f "$STATE_DIR/active" ]; then
            local src
            src=$(<"$STATE_DIR/active")
            jq -nc --arg src "$src" '{text: "󰊗", class: "active", tooltip: ("<b>Game Mode Active (" + $src + ")</b>\nClick to disable")}'
          else
            printf '{"text":"","class":"inactive"}\n'
          fi
        }

        cmd_status() {
          if [ -f "$STATE_DIR/active" ]; then
            printf 'active (%s)\n' "$(<"$STATE_DIR/active")"
          else
            printf 'inactive\n'
          fi
        }

        cmd="''${1:-status}"
        shift || true

        case "$cmd" in
          on)
            cmd_on "$@"
            ;;
          off)
            cmd_off "$@"
            ;;
          toggle)
            acquire_lock
            if [ -f "$STATE_DIR/active" ]; then
              cmd_off --source manual
            else
              cmd_on --source manual
            fi
            ;;
          sync-mangohud)
            cmd_sync_mangohud
            ;;
          waybar)
            cmd_waybar
            ;;
          status)
            cmd_status
            ;;
          *)
            echo "Usage: game-mode {on [--source manual|auto] [--launch-steam|--no-launch-steam]|off [--source manual|auto]|toggle|status|waybar|sync-mangohud}" >&2
            exit 1
            ;;
        esac
      '';
  };
}
