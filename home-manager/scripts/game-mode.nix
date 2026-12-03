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
  launchSteamDefault = hmCfg.programs.configured.hyprland.gameMode.launchSteamBigPicture or true;
  steamBin = lib.optionalString (config.programs.steam.enable or false) "${config.programs.steam.package}/bin/steam";
in {
  game-mode = helpers.mkScript {
    name = "game-mode";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.hyprland
      pkgs.jq
      pkgs.procps
      pkgs.swaynotificationcenter
      pkgs.systemd
    ];
    text =
      # bash
      ''
        STATE_DIR="''${XDG_RUNTIME_DIR:-/tmp}/hypr-game-mode"

        ensure_hypr_env() {
          if [ -z "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ]; then
            local sig
            sig=$(hyprctl instances -j 2>/dev/null | jq -r '.[0].instance // empty' || true)
            if [ -n "$sig" ]; then
              export HYPRLAND_INSTANCE_SIGNATURE="$sig"
            fi
          fi
        }

        refresh_waybar() {
          pkill -RTMIN+12 -x '\.?waybar(-wrapped)?' || true
        }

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
          if [ -n "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ]; then
            hyprctl dispatch "hl.dsp.exec_cmd(\"$steam_bin $steam_arg\")" >/dev/null 2>&1 || \
              "$steam_bin" "$steam_arg" </dev/null >/dev/null 2>&1 &
          else
            "$steam_bin" "$steam_arg" </dev/null >/dev/null 2>&1 &
          fi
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

          systemd-inhibit \
            --who=Hyprland-GameMode \
            --why="Game mode active" \
            --what=idle:sleep \
            sleep infinity </dev/null >/dev/null 2>&1 &
          printf '%s\n' "$!" > "$STATE_DIR/inhibit.pid"

          ${lib.optionalString host.hasPowerProfiles ''
          local prev_pm
          prev_pm=$("${scripts.powermode}" query 2>/dev/null || printf 'balanced')
          printf '%s\n' "$prev_pm" > "$STATE_DIR/prev-powermode"
          "${scripts.powermode}" performance >/dev/null 2>&1 || true
        ''}

          ensure_hypr_env
          hyprctl eval 'hl.config({ animations = { enabled = false }, decoration = { rounding = 0, dim_inactive = false, inactive_opacity = 1.0, shadow = { enabled = false }, blur = { enabled = false } }, general = { gaps_in = 0, gaps_out = 0 } })' >/dev/null 2>&1 || true

          ${lib.optionalString hasHyprsunset ''
          local nightlight_state="''${XDG_RUNTIME_DIR:-/tmp}/nightlight-state"
          if [ -r "$nightlight_state" ]; then
            cp -f "$nightlight_state" "$STATE_DIR/prev-nightlight"
          else
            printf 'auto\n' > "$STATE_DIR/prev-nightlight"
          fi
          "${scripts.nightlight}" off >/dev/null 2>&1 || true
        ''}

          local prev_dnd
          prev_dnd=$(swaync-client --get-dnd 2>/dev/null || printf 'false')
          printf '%s\n' "$prev_dnd" > "$STATE_DIR/prev-dnd"

          "${scripts.nixos-notify}" -u low -e -t 3000 -h string:synchronous:game-mode \
            "Game Mode Enabled" "Visuals minimized, notifications muted, idle inhibited" || true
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

          if [ ! -f "$STATE_DIR/active" ]; then
            return 0
          fi

          local cur_source
          cur_source=$(<"$STATE_DIR/active")
          if [ "$source" = "auto" ] && [ "$cur_source" = "manual" ]; then
            return 0
          fi

          if [ -r "$STATE_DIR/inhibit.pid" ]; then
            local inhibit_pid
            inhibit_pid=$(<"$STATE_DIR/inhibit.pid")
            if [ -n "$inhibit_pid" ]; then
              kill "$inhibit_pid" 2>/dev/null || true
            fi
          fi
          pkill -f 'systemd-inhibit --who=Hyprland-GameMode' 2>/dev/null || true

          ensure_hypr_env
          hyprctl reload >/dev/null 2>&1 || true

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
            cp -f "$STATE_DIR/prev-nightlight" "''${XDG_RUNTIME_DIR:-/tmp}/nightlight-state"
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
          "${scripts.nixos-notify}" -u low -e -t 3000 -h string:synchronous:game-mode \
            "Game Mode Disabled" "Desktop settings restored" || true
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
            if [ -f "$STATE_DIR/active" ]; then
              cmd_off --source manual
            else
              cmd_on --source manual
            fi
            ;;
          waybar)
            cmd_waybar
            ;;
          status)
            cmd_status
            ;;
          *)
            echo "Usage: game-mode {on [--source manual|auto] [--launch-steam|--no-launch-steam]|off [--source manual|auto]|toggle|status|waybar}" >&2
            exit 1
            ;;
        esac
      '';
  };
}
