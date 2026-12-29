/*
Opens a menu, for every bind, desktop entry, bar item and script:
`${scripts.menu} [--wait] NAME [ARG…]`. It returns as soon as the window is open,
with --wait when it is closed (0 if something was picked, 1 if not). Variables in
front of it reach the menu if it is registered for them.

The names: search clipboard emoji power ssh bluetooth wifi powermode nightlight
wallpaper lights buds obsidian gitlab pins calc translate airdrop remarkable ask
history projects schedules coding.

Until rofi is gone, a menu that wayland-shell does not have opens in rofi. So one
moves over by being registered, and nothing has to know here which ones did.
rofi-launch is named by its place in the profile and not as `scripts.rofi-launch`,
since scripts that rofi-launch itself starts (ocr-screenshot, …) open menus too.

The commands rofi-airdrop and rofi-remarkable open their menu through this script
as well, so what rofi-launch opens for them would come back here without an end.
It marks that with MENU_FALLBACK=NAME, and the second time we give up.
*/
{
  config,
  helpers,
  host,
  lib,
  scripts,
  systemArgs,
  ...
}: let
  home = config.home-manager.users.${systemArgs.username};
  sound = helpers.playSound "clipboard";
in {
  menu = helpers.mkScript {
    name = "menu";
    text = ''
      wait=()
      if [ "''${1:-}" = --wait ]; then
        wait=(--wait)
        shift
      fi
      name=''${1:?which menu}
      shift
      case "$name" in
        tasks) name=history ;;
        pinned-tabs) name=pins ;;
        coding-history) name=coding ;;
        cliphist) name=clipboard ;;
      esac
      ${lib.optionalString (!host.isDarwin && home.programs.configured.wayland-shell.enable) ''
        rc=0
        ${home.programs.wayland-shell.package}/bin/wayland-shell menu "''${wait[@]}" "$name" "$@" || rc=$?
        # 2: the shell does not run, the session is locked, or it has no such menu
        [ "$rc" -eq 2 ] || exit "$rc"
      ''}
      ${lib.optionalString (!host.isDarwin) ''
        if [ "''${MENU_FALLBACK:-}" = "$name" ]; then
          echo "menu: nothing opens $name" >&2
          ${scripts.nixos-notify} -u critical -n nix-mascot-confused "Could not open $name" \
            "wayland-shell does not run or does not have this menu." || true
          exit 2
        fi
      ''}
      [ "$name" != clipboard ] || name=cliphist
      # It always waits
      exec "${home.home.profileDirectory}/bin/rofi-launch" "$name" "$@"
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
