{
  pkgs,
  lib,
  config,
  systemArgs,
  host,
  helpers,
  ...
}: let
  hmCfg = config.home-manager.users.${systemArgs.username} or {};
  waybarCfg = hmCfg.programs.configured.waybar or {};
  weatherLocation = waybarCfg.weatherLocation or "Hamburg";
  coords = waybarCfg.weatherCoordinates or null;
  weatherPy =
    pkgs.writers.writePython3 "open-meteo-weather" {
      flakeIgnore = ["E501" "W503"];
    }
    (builtins.readFile ./weather/weather.py);
in {
  weather = helpers.mkScript {
    name = "weather";
    text = ''
      export WEATHER_LOCATION=${lib.escapeShellArg weatherLocation}
      ${lib.optionalString (coords != null) ''
        export WEATHER_LAT=${lib.escapeShellArg (toString coords.latitude)}
        export WEATHER_LON=${lib.escapeShellArg (toString coords.longitude)}
      ''}
      if [ "''${1:-}" = "refresh" ]; then
        ${weatherPy} waybar --refresh >/dev/null || true
        ${lib.optionalString (!host.isDarwin) (helpers.waybarSignal "RTMIN+13")}
        exit 0
      fi
      exec ${weatherPy} "$@"
    '';
  };
}
