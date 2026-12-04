{
  pkgs,
  scripts,
  helpers,
  ...
}: {
  rofi-powermode = helpers.mkScript {
    name = "rofi-powermode";
    text = ''
      # Options
      performance="󰓅 Performance"
      auto="󰾅 Auto"
      light="󰾆 Light"
      very_light=" Very Light"

      # Get current mode
      current_mode=$(${scripts.powermode} query || true)

      # Determine which one is currently selected for Rofi
      mode_label="Unknown"
      case "$current_mode" in
        performance)
          performance="󰓅 Performance (Active)"
          mode_label="Performance"
          ;;
        balanced)
          auto="󰾅 Auto (Active)"
          mode_label="Auto"
          ;;
        power-saver)
          light="󰾆 Light (Active)"
          mode_label="Light"
          ;;
        very-light)
          very_light=" Very Light (Active)"
          mode_label="Very Light"
          ;;
      esac

      power_info=""
      for bat in /sys/class/power_supply/BAT*; do
        if [ -r "$bat/capacity" ]; then
          cap=""
          st=""
          read -r cap <"$bat/capacity" || true
          [ -r "$bat/status" ] && { read -r st <"$bat/status" || true; }
          if [ -n "$cap" ]; then
            power_info="Battery ''${cap}%''${st:+ ($st)}"
            break
          fi
        fi
      done
      if [ -z "$power_info" ]; then
        for ac in /sys/class/power_supply/AC* /sys/class/power_supply/ADP*; do
          if [ -r "$ac/online" ]; then
            online=""
            read -r online <"$ac/online" || true
            if [ "$online" = "1" ]; then
              power_info="AC Power"
              break
            fi
          fi
        done
      fi
      mesg="Current: ''${mode_label}''${power_info:+ • $power_info}"

      options="$performance\n$auto\n$light\n$very_light"

      chosen="$(echo -e "$options" | ${pkgs.rofi}/bin/rofi -dmenu -i -p "Power Mode" -mesg "$mesg" -theme-str "entry {placeholder:\"Select Power Profile...\";}mainbox{padding: 40% 40%;}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 22;}" || true)"

      case "$chosen" in
        "$performance")
          ${scripts.powermode} performance
          ;;
        "$auto")
          ${scripts.powermode} auto
          ;;
        "$light")
          ${scripts.powermode} light
          ;;
        "$very_light")
          ${scripts.powermode} very-light
          ;;
      esac
    '';
  };
}
