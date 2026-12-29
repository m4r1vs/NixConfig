# The wallpapers to choose from (`menu wallpaper`), which relinks
# ~/.active_wallpaper.jpg; hyprlock reads that link
{
  config,
  lib,
  ...
}: {
  options.programs.configured.wallpapers.enable = lib.mkEnableOption "our wallpapers in ~/Pictures/Wallpapers";

  config = lib.mkIf config.programs.configured.wallpapers.enable {
    home.activation.copyWallpapers = lib.hm.dag.entryAfter ["writeBoundary"] ''
      run mkdir -p "$HOME/Pictures/Wallpapers"
      run cp -rn ${../wallpaper}/* "$HOME/Pictures/Wallpapers/" 2>/dev/null || true
      run chmod u+w -R "$HOME/Pictures/Wallpapers" 2>/dev/null || true
      # Link the copy in ~/Pictures, not the store path, so it survives garbage collection
      if [ ! -L "$HOME/.active_wallpaper.jpg" ]; then
        run ln -s "$HOME/Pictures/Wallpapers/Birch_Trunks.jpg" "$HOME/.active_wallpaper.jpg"
      fi
    '';
  };
}
