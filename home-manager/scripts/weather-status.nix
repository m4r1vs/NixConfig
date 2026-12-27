{
  pkgs,
  scripts,
  helpers,
  ...
}: {
  weather-status = helpers.mkScript {
    name = "weather-status";
    runtimeInputs = [pkgs.coreutils];
    text =
      # bash
      ''
        # Prints date/weather strings for hyprlock (`--date`, `--weather`,
        # `--date-pango`, `--weather-pango`, or combined default).
        #
        # hyprlock runs its cmd[] children synchronously and refuses to exit while one
        # is still alive, so this must always return fast. `scripts.weather` shares its
        # Open-Meteo cache with Waybar and falls back to stale cache whenever offline.
        get_weather() {
          local w
          w=$(timeout -k 1 3 ${scripts.weather} hyprlock 2>/dev/null || true)
          if [ -n "$w" ]; then
            printf '%s' "$w"
          else
            printf '󰖐 --'
          fi
        }

        case "''${1-}" in
          --date)
            date +"%a, %b %d"
            ;;
          --date-pango)
            printf '<span font_weight="600" font_features="tnum=1">%s</span>\n' "$(date +"%a, %b %d")"
            ;;
          --weather)
            printf '%s\n' "$(get_weather)"
            ;;
          --weather-pango)
            printf '<span font_weight="700" font_features="tnum=1">%s</span>\n' "$(get_weather)"
            ;;
          *)
            weather=$(timeout -k 1 3 ${scripts.weather} hyprlock 2>/dev/null || true)
            day=$(date +"%a, %b %d")
            if [ -n "$weather" ]; then
              printf '%s  %s\n' "$day" "$weather"
            else
              printf '%s\n' "$day"
            fi
            ;;
        esac
      '';
  };
}
