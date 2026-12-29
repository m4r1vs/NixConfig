/*
Our own shell (https://github.com/m4r1vs/marius-wayland-shell), which takes over
from rofi menu by menu. So far it has a launcher, the clipboard history and an
emoji picker: `wayland-shell menu search|clipboard|emoji`. `shellMenu` in
hyprland.nix binds them and falls back to rofi.

Menus that depend on this configuration are plugins, programs that are added to
`programs.wayland-shell.menus` by the module they belong to. Those of
hey-computer belong into the Home Manager module of its own repository.
*/
{
  config,
  inputs,
  lib,
  scripts,
  ...
}: let
  cfg = config.programs.configured.wayland-shell;
in {
  imports = [inputs.marius-wayland-shell.homeManagerModules.default];

  options.programs.configured.wayland-shell.enable = lib.mkEnableOption "our own shell, next to rofi";

  config = lib.mkIf cfg.enable {
    programs.wayland-shell = {
      enable = true;
      font = ''"SFProDisplay Nerd Font", sans-serif'';
      # Written by scripts.material-theme
      theme = "${config.home.homeDirectory}/.theme/theme.json";
      pasteCommand = "${scripts.paste-string}";
    };
    # GLib starts programs with Terminal=true in it, and does not know Ghostty
    xdg.terminal-exec = {
      enable = true;
      settings.default = ["com.mitchellh.ghostty.desktop"];
    };
  };
}
