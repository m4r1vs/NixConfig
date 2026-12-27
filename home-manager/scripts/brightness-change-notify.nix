{
  pkgs,
  scripts,
  helpers,
  ...
}: {
  brightness-change-notify = helpers.mkScript {
    name = "brightness-change-notify";
    runtimeInputs = [
      pkgs.inotify-tools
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

        ${helpers.notifyBrightness scripts.nixos-notify}

        # One long-running watcher, so no change is missed between restarts
        while read -r _; do
          if current_percent=$(get_brightness_percent); then
            notify_brightness "$current_percent"
            (${scripts.sync-external-brightness} --debounce "$current_percent" >/dev/null 2>&1 &)
          fi
        done < <(inotifywait -m -q -e modify "$BRIGHTNESS_FILE")

        echo "inotifywait stopped monitoring $BRIGHTNESS_FILE. Exiting." >&2
        exit 1
      '';
  };
}
