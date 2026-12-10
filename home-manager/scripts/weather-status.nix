{
  pkgs,
  scripts,
  helpers,
  ...
}: {
  weather-status = helpers.mkScript {
    name = "weather-status";
    text =
      # bash
      ''
        # Prints "<date>  <icon> <temp>°" for hyprlock / status bars.
        #
        # hyprlock runs its cmd[] children synchronously and refuses to exit while one
        # is still alive, so this must always return fast and always print something.
        # scripts.weather shares its Open-Meteo cache with Waybar, returning immediately
        # on cache hit and falling back to stale cache whenever offline.
        weather=$(${pkgs.coreutils}/bin/timeout -k 1 3 ${scripts.weather} hyprlock 2>/dev/null || true)
        date=$(${pkgs.coreutils}/bin/date +"%a, %b %d")

        if [ -n "$weather" ]; then
          echo "$date  $weather"
        else
          echo "$date"
        fi

        exit 0
      '';
  };
}
