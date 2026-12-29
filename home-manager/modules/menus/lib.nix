# What the files next to this one share, see default.nix
{
  config,
  lib,
  pkgs,
  scripts,
}: let
  /*
  In the settings of every menu, for `Common` in pkgs/menus/src/common. The service
  of the shell has a smaller environment than a terminal, so all that a menu starts
  or reads is named here or in its own settings, with its whole path. `null` turns
  something off. The files are in the Nix store: only paths of secrets, never one
  */
  common = {
    notify = ["${scripts.nixos-notify}"];
    sound =
      if scripts.menu-sound == null
      then null
      else ["${scripts.menu-sound}"];
    copy = ["${pkgs.wl-clipboard}/bin/wl-copy"];
    # Reads the clipboard
    clipboard = ["${pkgs.wl-clipboard}/bin/wl-paste" "--no-newline"];
    # Presses the keys for it, in the window that has the focus again
    paste = ["${scripts.paste-string}"];
    open = ["${pkgs.xdg-utils}/bin/xdg-open"];
    curl = "${lib.getExe pkgs.curl}";
    # Something new for Computer in the bar, as helpers.wakeHeyComputerWatcher
    waybar_signal = ["${pkgs.procps}/bin/pkill" "-USR1" "-f" "waybar-hey-computer watch"];
    locale = "en_US.UTF-8";
    config_home = config.xdg.configHome;
    cache_home = config.xdg.cacheHome;
    # $XDG_RUNTIME_DIR
    runtime_dir = null;
  };
in rec {
  enabled = config.programs.configured.wayland-shell.enable;
  # A menu that is a program of its own, with its first arguments
  program = argv: {run = argv;};
  # One of pkgs/menus, with its settings on top of the common ones
  rust = name: settings:
    program ["${pkgs.menus}/bin/menus" name "${pkgs.writeText "menu-${name}.json" (builtins.toJSON (common // settings))}"];
}
