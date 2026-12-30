/*
Our own shell (https://github.com/m4r1vs/marius-wayland-shell), with the menus of
Linux. Everything opens them through `scripts.menu`.

search, clipboard, emoji, power, ssh, bluetooth and wifi are built in. Those that
depend on this configuration are plugins, programs in `programs.wayland-shell.menus`:
the ones of this repository are in ./menus, those of hey-computer in the Home
Manager module of its own repository.
*/
{
  config,
  host,
  inputs,
  lib,
  osConfig,
  pkgs,
  scripts,
  ...
}: let
  cfg = config.programs.configured.wayland-shell;
  systemctl = "${pkgs.systemd}/bin/systemctl";
  hasWindows = lib.attrByPath ["configured" "limine" "windowsRebootHelper"] null osConfig != null;
  exitHyprland = host.windowManager == "hyprland" && config.programs.configured.hyprland.powerMenuExit;
in {
  imports = [inputs.marius-wayland-shell.homeManagerModules.default];

  options.programs.configured.wayland-shell.enable = lib.mkEnableOption "our own shell, which has the menus of the desktop";

  config = lib.mkIf cfg.enable {
    programs.wayland-shell = {
      enable = true;
      package = pkgs.wayland-shell;
      font = ''"SFProDisplay Nerd Font", sans-serif'';
      # Written by scripts.material-theme
      theme = "${config.home.homeDirectory}/.theme/theme.json";
      pasteCommand = "${scripts.paste-string}";
      power = {
        lock = ["${pkgs.systemd}/bin/loginctl" "lock-session"];
        suspend = [systemctl "suspend"];
        hibernate = [systemctl "hibernate"];
        shutdown = [systemctl "poweroff"];
        reboot = [systemctl "reboot"];
        firmware = [systemctl "reboot" "--firmware-setup"];
        # Lets the browsers write their profiles first
        wrap = ["${scripts.graceful-run}"];
        entries =
          lib.optional hasWindows {
            id = "windows";
            title = "Windows";
            icon = "windows";
            keywords = "reboot into Windows";
            confirm = "Reboot into Windows?";
            run = ["${scripts.reboot-to-windows}"];
          }
          ++ lib.optional exitHyprland {
            id = "hyprland";
            title = "Restart hyprland";
            icon = "hyprland";
            confirm = "Restart hyprland?";
            run = ["${pkgs.hyprland}/bin/hyprctl" "dispatch" "hl.dsp.exit()"];
          };
      };
      ssh = {
        terminal = ["${lib.getExe pkgs.ghostty}" "--title=ssh {host}" "-e"];
        # Into a running tmux, else a login shell. All of it is expanded over there
        remote = ''PATH="$PATH:$HOME/.nix-profile/bin:$HOME/.local/state/nix/profile/bin:/etc/profiles/per-user/''${USER:-$(id -un)}/bin:/run/current-system/sw/bin:/opt/homebrew/bin:/usr/local/bin"; if command -v tmux >/dev/null 2>&1 && tmux has-session 2>/dev/null; then exec tmux attach; else exec "''${SHELL:-/bin/sh}" -l; fi'';
        # PowerShell, no POSIX shell and no tmux
        plainHosts = ["windows" "windows.local"];
      };
    };
    # GLib starts programs with Terminal=true in it, and does not know Ghostty
    xdg.terminal-exec = {
      enable = true;
      settings.default = ["com.mitchellh.ghostty.desktop"];
    };
  };
}
