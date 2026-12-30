/*
The menus of wayland-shell that depend on this configuration, one file each. A
file registers its menu under the condition that its bind and its desktop entry
have too, and `scripts.menu` opens it from the shell from then on:

  {config, host, lib, pkgs, scripts, ...}: let
    menus = import ./lib.nix {inherit config lib pkgs scripts;};
  in {
    config = lib.mkIf (menus.enabled && host.hasPowerProfiles) {
      programs.wayland-shell.menus.powermode = menus.rust "powermode" {powermode = "${scripts.powermode}";};
    };
  }

`view` next to `run` is the first page of the program, which the window shows if there
are no rows after a moment. With the same `id` and `input`, what is typed that early is
not lost. `busy` in it opens the window without waiting, for menus that are slow anyway.

Those in Rust are in pkgs/menus, those in Python next to their scripts.
*/
{lib, ...}: {
  imports =
    lib.mapAttrsToList (name: _: ./. + "/${name}")
    (lib.filterAttrs (name: type: type == "regular" && lib.hasSuffix ".nix" name && !lib.elem name ["default.nix" "lib.nix"])
      (builtins.readDir ./.));
}
