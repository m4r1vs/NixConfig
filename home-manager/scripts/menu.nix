/*
Opens a menu, for every bind, desktop entry, bar item and script:
`${scripts.menu} [--wait] NAME [ARG…]`. It returns as soon as the window is open,
with --wait when it is closed (0 if something was picked, 1 if not). Variables in
front of it reach the menu if it is registered for them.

The names: search clipboard emoji power ssh bluetooth wifi (built into wayland-shell),
powermode nightlight wallpaper lights buds obsidian gitlab pins calc translate airdrop
remarkable (modules/menus), projects schedules coding (hey-computer in wayland-shell),
and ask history (hey-computer's native GTK4 layer-shell overlay).

If the shell does not run, this starts it. A menu that cannot be opened is a
notification and exit code 2. On macOS the menus are those of rofi-launch.
*/
{
  config,
  helpers,
  host,
  lib,
  pkgs,
  scripts,
  systemArgs,
  ...
}: let
  home = config.home-manager.users.${systemArgs.username};
  hasHeyComputer = home.programs.configured.hey-computer.enable or false;
  heyComputerOverlay = lib.getExe' home.programs.hey-computer.package "hey-computer-overlay";
  sound = helpers.playSound "clipboard";
  systemctl = "${pkgs.systemd}/bin/systemctl";
  fail = ''
    fail() {
      echo "menu: could not open $1: $2" >&2
      ${scripts.nixos-notify} -u critical -n nix-mascot-confused "Could not open $1" "$2" || true
      exit 2
    }
  '';
in {
  menu = helpers.mkScript {
    name = "menu";
    text =
      if host.isDarwin
      then ''
        # It always waits
        [ "''${1:-}" != --wait ] || shift
        name=''${1:?which menu}
        shift
        [ "$name" != clipboard ] || name=cliphist
        exec ${scripts.rofi-launch} "$name" "$@"
      ''
      else if home.programs.configured.wayland-shell.enable
      then ''
        wait=()
        if [ "''${1:-}" = --wait ]; then
          wait=(--wait)
          shift
        fi
        name=''${1:?which menu}
        shift
        ${fail}
        ${lib.optionalString hasHeyComputer ''
          # Ask & Conversations use hey-computer's native GTK4 layer-shell overlay
          # (matches Android's quick-launch / ConversationPicker and macOS --ask).
          # The CLI synchronously stages attachments before returning, so callers
          # that pass --wait (tmux, ocr-screenshot) can clean up temp files safely.
          case "$name" in
            ask | history)
              overlay=${heyComputerOverlay}
              args=()
              if [ "$name" = history ]; then
                args=(--history "$@")
              elif [ "$#" -gt 0 ] && [ -n "''${1:-}" ] && [[ "''${1:-}" != -* ]]; then
                args=(--reply "$1" "''${@:2}")
              else
                args=("$@")
              fi
              rc=0
              why=$("$overlay" "''${args[@]}" 2>&1 >/dev/null) || rc=$?
              [ "$rc" -eq 0 ] && exit 0
              ${systemctl} --user start hey-computer-overlay.service >/dev/null 2>&1 || true
              rc=0
              why=$("$overlay" "''${args[@]}" 2>&1 >/dev/null) || rc=$?
              [ "$rc" -eq 0 ] && exit 0
              why=''${why##*$'\n'}
              fail "$name" "''${why:-hey-computer-overlay failed}"
              ;;
          esac
        ''}
        shell=${home.programs.wayland-shell.package}/bin/wayland-shell
        open_menu() {
          rc=0
          why=$("$shell" menu "''${wait[@]}" "$name" "$@" 2>&1 >/dev/null) || rc=$?
          # 2: the shell does not run, the session is locked, or it has no such menu
          [ "$rc" -eq 2 ] || exit "$rc"
        }

        open_menu "$@"
        # It does not run, or was started a moment ago and does not listen yet
        if ! "$shell" get >/dev/null 2>&1; then
          ${systemctl} --user start wayland-shell.service || true
          for _ in {1..40}; do
            ! "$shell" get >/dev/null 2>&1 || break
            ${pkgs.coreutils}/bin/sleep 0.05
          done
        fi
        open_menu "$@"
        why=''${why##*$'\n'}
        # Else it says that there is no socket
        "$shell" get >/dev/null 2>&1 || why="wayland-shell does not run"
        fail "$name" "''${why#wayland-shell: }"
      ''
      else ''
        [ "''${1:-}" != --wait ] || shift
        ${fail}
        fail "''${1:?which menu}" "wayland-shell is turned off on this host"
      '';
  };

  # For the settings of the menus (modules/menus/lib.nix), which cannot see the
  # system's options. null if the sound is off
  menu-sound =
    if sound == ""
    then null
    else
      helpers.mkScript {
        name = "menu-sound";
        text = sound;
      };
}
