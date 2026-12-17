/*
Starts the macOS counterparts of the apps Hyprland opens at login
(programs.configured.hyprland.startupApps entries whose `darwin.bundle` is
set), each from a launchd agent that runs once at login. `open -g` keeps them
in the background; yabai's rules move their windows to their Space.
*/
{
  lib,
  config,
  systemArgs,
  ...
}:
with lib; let
  cfg = config.services.configured.startup-apps;
  hm = config.home-manager.users.${systemArgs.username};
  hmApps = "${hm.home.homeDirectory}/${hm.targets.darwin.copyApps.directory}";
  bundlePath = bundle:
    if hasPrefix "/" bundle
    then bundle
    else "${hmApps}/${bundle}";
  agentName = bundle: "startup-" + toLower (replaceStrings [" " "(" ")"] ["-" "" ""] (removeSuffix ".app" (baseNameOf bundle)));
  apps = filter (app: app.darwin != null && app.darwin.bundle != null) hm.programs.configured.hyprland.startupApps;
in {
  options.services.configured.startup-apps = {
    enable = mkEnableOption "launchd agents that open the startup apps at login";
  };

  config = mkIf cfg.enable {
    home-manager.users.${systemArgs.username}.launchd.agents = listToAttrs (map (app:
      nameValuePair (agentName app.darwin.bundle) {
        enable = true;
        config = {
          ProgramArguments = ["/usr/bin/open" "-g" "-a" (bundlePath app.darwin.bundle)];
          RunAtLoad = true;
        };
      })
    apps);
  };
}
