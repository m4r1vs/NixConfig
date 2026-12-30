{
  config,
  lib,
  pkgs,
  scripts,
  ...
}: let
  menus = import ./lib.nix {inherit config lib pkgs scripts;};
  home = config.home.homeDirectory;
in {
  config = lib.mkIf menus.enabled {
    programs.wayland-shell.menus.wallpaper =
      menus.rust "wallpaper" {
        # As custom-wallpaper-theme has them
        directory = "${home}/Pictures/Wallpapers";
        current = "${home}/.active_wallpaper.jpg";
        set = ["${scripts.custom-wallpaper-theme}" "--wallpaper"];
        theme = ["${scripts.custom-wallpaper-theme}" "--theme"];
        magick = "${pkgs.imagemagick}/bin/magick";
      }
      // {
        view = {
          id = "main";
          layout = "tiles";
          columns = 3;
          width = "wide";
          accent = "secondary";
          search = "title";
          placeholder = "Find a Wallpaper…";
          icon.name = "find";
        };
      };
  };
}
