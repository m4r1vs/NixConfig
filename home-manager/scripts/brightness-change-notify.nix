{
  pkgs,
  scripts,
  helpers,
  ...
}: let
  # LG 27GM950B-B (external display synced with laptop backlight in SDR mode)
  lgMonitorDesc = "LG Electronics LG ULTRAGEAR+ 605NTLEM5160";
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
        debounce=false
        if [ "''${1:-}" = "--debounce" ]; then
          debounce=true
          shift
        fi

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
        lock_file="$runtime_dir/external-brightness-sync.lock"

        printf '%s\n' "$target" > "$target_file"

        # Coalesce rapid brightness steps: if a sync worker is already running,
        # it will pick up the updated target_file on its next iteration.
        exec 9>"$lock_file"
        flock -n 9 || exit 0

        if [ -z "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ]; then
          sig=$(hyprctl instances -j 2>/dev/null | jq -r '.[0].instance // empty' || true)
          if [ -n "$sig" ]; then
            export HYPRLAND_INSTANCE_SIGNATURE="$sig"
          fi
        fi

        last_applied=""
        first=true
        while true; do
          if [ "$debounce" = true ] || [ "$first" = false ]; then
            sleep 0.15
          fi
          first=false

          read -r current_target < "$target_file" 2>/dev/null || break
          if ! [[ "$current_target" =~ ^[0-9]+$ ]] || [ "$current_target" = "$last_applied" ]; then
            break
          fi
          last_applied="$current_target"

          monitor_info=$(
            hyprctl monitors -j 2>/dev/null \
              | jq -r --arg desc "${lgMonitorDesc}" '
                  [.[] | select(.description == $desc and (.disabled | not))]
                  | if length > 0 then "\(.[0].name)\t\(.[0].colorManagementPreset // "srgb")" else empty end
                ' \
              || true
          )
          [ -n "$monitor_info" ] || break

          IFS=$'\t' read -r connector preset <<< "$monitor_info"
          case "$preset" in
            hdr | hdredid)
              # Only sync DDC/CI backlight in SDR mode
              break
              ;;
          esac

          # DisplayPort exposes its AUX DDC/CI bus directly under card*-DP-*/i2c-*;
          # HDMI/DVI fall back to the card*-*/ddc symlink.
          bus=""
          for candidate in /sys/class/drm/card*-"''${connector}"/i2c-* /sys/class/drm/card*-"''${connector}"/ddc; do
            [ -e "$candidate" ] || continue
            i2c_dev=$(basename "$(readlink -f "$candidate")")
            candidate_bus="''${i2c_dev#i2c-}"
            if [[ "$candidate_bus" =~ ^[0-9]+$ ]] && [ -w "/dev/i2c-$candidate_bus" ]; then
              bus="$candidate_bus"
              break
            fi
          done

          if [ -n "$bus" ]; then
            ddcutil --bus "$bus" --noverify --sleep-multiplier .4 setvcp 10 "$current_target" >/dev/null 2>&1 || true
          fi
        done
      '';
  };

  brightness-change-notify = helpers.mkScript {
    name = "brightness-change-notify";
    runtimeInputs = [
      pkgs.inotify-tools
      pkgs.libnotify
    ];
    text =
      # bash
      ''
        BACKLIGHT_DIR=""
        for dev in /sys/class/backlight/*; do
          if [ -r "$dev/brightness" ] && [ -r "$dev/max_brightness" ]; then
            BACKLIGHT_DIR="$dev"
            break
          fi
        done

        if [ -z "$BACKLIGHT_DIR" ]; then
          echo "No readable backlight device found in /sys/class/backlight/" >&2
          exit 0
        fi

        BRIGHTNESS_FILE="$BACKLIGHT_DIR/brightness"
        MAX_BRIGHTNESS_FILE="$BACKLIGHT_DIR/max_brightness"

        get_brightness_percent() {
          local current max
          read -r current < "$BRIGHTNESS_FILE" || return 1
          read -r max < "$MAX_BRIGHTNESS_FILE" || return 1

          if ! [[ "$current" =~ ^[0-9]+$ ]] || ! [[ "$max" =~ ^[0-9]+$ ]] || [ "$max" -eq 0 ]; then
            echo "Error reading brightness values" >&2
            return 1
          fi
          echo $((100 * current / max))
        }

        send_notification() {
          local percent="$1"
          local nerd_icon
          if [ "$percent" -eq 0 ]; then
            nerd_icon="󰃚"
          elif [ "$percent" -le 15 ]; then
            nerd_icon="󰃛"
          elif [ "$percent" -le 30 ]; then
            nerd_icon="󰃜"
          elif [ "$percent" -le 50 ]; then
            nerd_icon="󰃝"
          elif [ "$percent" -le 70 ]; then
            nerd_icon="󰃞"
          elif [ "$percent" -le 90 ]; then
            nerd_icon="󰃟"
          else
            nerd_icon="󰃠"
          fi
          notify-send -e \
            -u low \
            -h "int:value:$percent" \
            -h string:synchronous:brightness-change-notify \
            -t 1600 \
            "Backlight $nerd_icon" "''${percent}%" || true
        }

        # One long-running watcher, so no change is missed between restarts
        while read -r _; do
          if current_percent=$(get_brightness_percent); then
            send_notification "$current_percent"
            (${scripts.sync-external-brightness} --debounce "$current_percent" >/dev/null 2>&1 &)
          fi
        done < <(inotifywait -m -q -e modify "$BRIGHTNESS_FILE")

        echo "inotifywait stopped monitoring $BRIGHTNESS_FILE. Exiting." >&2
        exit 1
      '';
  };
}
