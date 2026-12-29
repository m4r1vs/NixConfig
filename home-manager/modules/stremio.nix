{
  lib,
  config,
  pkgs,
  ...
}:
with lib; let
  cfg = config.programs.configured.stremio;
in {
  options.programs.configured.stremio = {
    enable = mkEnableOption "Stremio streaming media center";
  };

  config = mkIf cfg.enable {
    home.packages = [pkgs.stremio-linux-shell];

    # Match Hyprland's borderless tiling aesthetic by hiding the Adwaita header bar.
    dconf.settings."com/stremio/stremio" = {
      no-window-decorations = true;
    };

    # Route stremio:// addon install links from Zen/Helium directly to Stremio.
    xdg.mimeApps.defaultApplications = mkIf config.configured.xdg.enable {
      "x-scheme-handler/stremio" = ["com.stremio.Stremio.desktop"];
    };

    # stremio-linux-shell requests idle inhibition via the XDG Inhibit portal,
    # which has no GNOME/Xfce session-manager backend on Hyprland. Prevent
    # hypridle from dimming/locking the screen during fullscreen playback.
    wayland.windowManager.hyprland.settings.window_rule = mkIf config.programs.configured.hyprland.enable [
      {
        match.initial_class = "^(com\\.stremio\\.Stremio)$";
        idle_inhibit = "fullscreen";
      }
    ];
  };
}
