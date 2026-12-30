# Translates and rewrites text, typed or from the clipboard (pkgs/menus/src/translate.rs)
{
  config,
  lib,
  pkgs,
  scripts,
  ...
}: let
  menus = import ./lib.nix {inherit config lib pkgs scripts;};
in {
  config = lib.mkIf menus.enabled {
    programs.wayland-shell.menus.translate =
      menus.rust "translate" {
        trans = "${pkgs.translate-shell}/bin/trans";
        # null: only translations, all with translate-shell
        hey_computer =
          if config.programs.configured.hey-computer.enable
          then lib.getExe config.programs.hey-computer.package
          else null;
        languages = "${config.xdg.stateHome}/wayland-shell/translate-languages.json";
      }
      // {
        view = {
          id = "main";
          columns = 3;
          input = "query";
          accent = "secondary";
          placeholder =
            if config.programs.configured.hey-computer.enable
            then "Translate or rewrite text…"
            else "Translate text…";
          icon.name = "translate";
          busy = true;
        };
      };
  };
}
