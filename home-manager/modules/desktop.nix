{
  lib,
  host,
  ...
}:
with lib; {
  config = mkIf (host.windowManager == "hyprland") {
    programs.configured = {
      hyprland.enable = true;
      hyprlock.enable = true;
      waybar.enable = true;
    };
    services = {
      awww.enable = true;
    };
  };
}
