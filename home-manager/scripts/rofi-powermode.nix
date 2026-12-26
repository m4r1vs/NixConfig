{
  pkgs,
  scripts,
  helpers,
  ...
}: {
  rofi-powermode = helpers.mkScript {
    name = "rofi-powermode";
    text = ''
      ${helpers.rofiRows}

      # As `powermode` takes and as `powermode query` prints them
      modes=(performance auto light very-light)
      names=(performance balanced power-saver very-light)
      labels=("Performance" "Auto" "Light" "Very Light")

      current=$(${scripts.powermode} query || true)

      rows() {
        local i
        for i in "''${!modes[@]}"; do
          if [ "''${names[i]}" = "$current" ]; then
            rofi_row "''${names[i]}" "''${labels[i]}" "Active" active true
          else
            rofi_row "''${names[i]}" "''${labels[i]}"
          fi
        done
      }

      # The battery, or else the power supply, for the search field
      status=""
      glyph=""
      for bat in /sys/class/power_supply/BAT*; do
        if [ -r "$bat/capacity" ]; then
          cap=""
          st=""
          read -r cap <"$bat/capacity" || true
          [ -r "$bat/status" ] && { read -r st <"$bat/status" || true; }
          if [[ "$cap" =~ ^[0-9]+$ ]]; then
            status="$cap%''${st:+ · $st}"
            levels=(󰁺 󰁻 󰁼 󰁽 󰁾 󰁿 󰂀 󰂁 󰂂 󰁹)
            glyph="''${levels[cap < 10 ? 0 : cap >= 100 ? 9 : cap / 10 - 1]}"
            case "$st" in
              Charging) glyph=󰂄 ;;
              "Not charging" | Full) glyph=󰚥 ;;
            esac
            break
          fi
        fi
      done
      if [ -z "$status" ]; then
        for ac in /sys/class/power_supply/AC* /sys/class/power_supply/ADP*; do
          if [ -r "$ac/online" ]; then
            online=""
            read -r online <"$ac/online" || true
            if [ "$online" = "1" ]; then
              status="AC Power"
              glyph=󰚥
              break
            fi
          fi
        done
      fi

      ${helpers.rofiView "powermode"}
      [ -z "$glyph" ] || rofi_view+=(-theme-str "textbox-icon { content: \"$glyph\"; }")
      chosen=$(rows | ${pkgs.rofi}/bin/rofi "''${rofi_view[@]}" -dmenu -i -no-custom -format i -p "$status" || true)

      if [[ "$chosen" =~ ^[0-9]+$ ]]; then
        ${scripts.powermode} "''${modes[chosen]}"
      fi
    '';
  };
}
