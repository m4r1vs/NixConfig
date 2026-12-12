{
  pkgs,
  helpers,
  ...
}: {
  adjust-kbd-brightness = helpers.mkScript {
    name = "adjust-kbd-brightness";
    runtimeInputs = [
      pkgs.brightnessctl
      pkgs.libnotify
    ];
    text =
      # bash
      ''
        direction="''${1:-}"
        case "$direction" in
          up | down) ;;
          *)
            echo "Usage: adjust-kbd-brightness <up|down>" >&2
            exit 1
            ;;
        esac

        dev_path=""
        for candidate in /sys/class/leds/*kbd_backlight*; do
          if [ -r "$candidate/brightness" ] && [ -r "$candidate/max_brightness" ]; then
            dev_path="$candidate"
            break
          fi
        done
        [ -n "$dev_path" ] || exit 0

        dev_name="''${dev_path##*/}"
        read -r max < "$dev_path/max_brightness" || exit 0
        if ! [[ "$max" =~ ^[0-9]+$ ]] || [ "$max" -eq 0 ]; then
          exit 0
        fi

        if [ "$max" -le 10 ]; then
          if [ "$direction" = "up" ]; then
            step="+1"
          else
            step="1-"
          fi
        else
          if [ "$direction" = "up" ]; then
            step="+10%"
          else
            step="10%-"
          fi
        fi

        brightnessctl -q -d "$dev_name" set "$step"

        read -r cur < "$dev_path/brightness" || exit 0
        if ! [[ "$cur" =~ ^[0-9]+$ ]]; then
          exit 0
        fi

        percent=$(( (cur * 100 + max / 2) / max ))
        notify-send -e \
          -u low \
          -i "${../../assets/nix-flake/with-lantern.png}" \
          -h "int:value:$percent" \
          -h string:synchronous:kbd-brightness-change-notify \
          -t 1600 \
          "Keyboard Backlight 󰌌" "''${percent}%" || true
      '';
  };
}
