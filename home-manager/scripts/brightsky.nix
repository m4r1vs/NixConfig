/*
Local weather, hourly forecast, bike-commute check, and DWD warnings via Bright Sky
(official Deutscher Wetterdienst data, defaulting to the host's configured city/coordinates).
*/
{
  pkgs,
  lib,
  config,
  systemArgs,
  helpers,
  ...
}: let
  hmCfg = config.home-manager.users.${systemArgs.username} or {};
  waybarCfg = hmCfg.programs.configured.waybar or {};
  darkmanCfg = hmCfg.services.configured.darkman or {};
  weatherLocation = waybarCfg.weatherLocation or "Hamburg";
  coords = waybarCfg.weatherCoordinates or null;
  defaultLat =
    if coords != null
    then toString coords.latitude
    else toString (darkmanCfg.latitude or 53.5511);
  defaultLon =
    if coords != null
    then toString coords.longitude
    else toString (darkmanCfg.longitude or 9.9937);
  brightskyPy = pkgs.writers.writePython3 "brightsky-weather" {
    flakeIgnore = ["E501" "W503"];
  } (builtins.readFile ./brightsky/brightsky.py);
in {
  brightsky = helpers.mkScript {
    name = "brightsky";
    text = ''
      export BRIGHTSKY_LOCATION=${lib.escapeShellArg weatherLocation}
      export BRIGHTSKY_LAT=${lib.escapeShellArg defaultLat}
      export BRIGHTSKY_LON=${lib.escapeShellArg defaultLon}
      export BRIGHTSKY_TZ="Europe/Berlin"
      exec ${brightskyPy} "$@"
    '';
  };
}
