# Super+N, "Search Pinned Tabs"
{
  config,
  host,
  lib,
  pkgs,
  scripts,
  ...
}: let
  menus = import ./lib.nix {inherit config lib pkgs scripts;};
  configured = config.programs.configured;
in {
  config = lib.mkIf (menus.enabled && host.isDev && configured.browser-integration.enable) {
    programs.wayland-shell.menus.pins =
      menus.rust "pins" {
        browser_ctl = "${pkgs.nixos-browser-extension.browser-ctl}/bin/nixos-browser-ctl";
        hyprctl = "${pkgs.hyprland}/bin/hyprctl";
        windows = lib.listToAttrs (map (browser: lib.nameValuePair browser.name browser.windowClass) configured.browser.resolved.all);
      }
      // {
        view = {
          id = "main";
          input = "query";
          placeholder = "Jump to Pinned Tab…";
          icon.name = "pin";
          busy = true;
        };
      };
  };
}
