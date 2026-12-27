{
  pkgs,
  helpers,
  ...
}: {
  battery-status = helpers.mkScript {
    name = "battery-status";
    runtimeInputs = [pkgs.coreutils];
    text =
      # bash
      ''
        pango=0
        if [ "''${1-}" = "--pango" ]; then
          pango=1
        fi

        emit() {
          local icon="$1" pct="$2"
          if [ "$pango" -eq 1 ]; then
            local sep="&#8201;"
            if [ "$icon" = "" ]; then
              sep=" "
            fi
            printf '<span font_weight="700" font_features="tnum=1">%s%s%s</span>\n' "$icon" "$sep" "$pct"
          else
            printf '%s %s\n' "$icon" "$pct"
          fi
        }

        for bat in /sys/class/power_supply/BAT*; do
          if [ -d "$bat" ]; then
            status=$(cat "$bat/status" 2>/dev/null || true)
            capacity=$(cat "$bat/capacity" 2>/dev/null || true)
            [ -n "$capacity" ] || exit 0

            if [ "$status" = "Full" ] || { [ "$status" = "Unknown" ] && [ "$capacity" = "100" ]; }; then
              emit "󱟢" "100%"
            elif [ "$status" = "Charging" ]; then
              emit "" "$capacity%"
            elif [ "$capacity" -le 20 ]; then
              emit "󰁺" "$capacity%"
            elif [ "$capacity" -le 40 ]; then
              emit "󰁼" "$capacity%"
            elif [ "$capacity" -le 60 ]; then
              emit "󰁾" "$capacity%"
            elif [ "$capacity" -le 80 ]; then
              emit "󰂀" "$capacity%"
            else
              emit "󰂁" "$capacity%"
            fi
            exit 0
          fi
        done

        exit 0
      '';
  };
}
