# Questions to Wolfram|Alpha, and to Computer if it has no answer (pkgs/menus/src/calc.rs)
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
    programs.wayland-shell.menus.calc =
      menus.rust "calc" {
        # The same as in scripts/rofi-calculator.nix, which macOS uses
        wolfram = "https://api.wolframalpha.com/v1/result?appid=5H4A34-8PTG87GH54&units=metric&i=";
        # null: ChatGPT opens instead
        hey_computer =
          if config.programs.configured.hey-computer.enable
          then lib.getExe config.programs.hey-computer.package
          else null;
        # A window of its own, that a restart of the shell does not close
        scope = ["${pkgs.systemd}/bin/systemd-run" "--user" "--scope" "--quiet" "--collect" "--"];
      }
      // {
        view = {
          id = "main";
          input = "query";
          placeholder = "Ask a Question…";
          icon.name = "calculator";
        };
      };
  };
}
