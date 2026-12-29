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

Those in Rust are in pkgs/menus. One that is still a stub there has no file here.
*/
{lib, ...}: {
  imports =
    lib.mapAttrsToList (name: _: ./. + "/${name}")
    (lib.filterAttrs (name: type: type == "regular" && lib.hasSuffix ".nix" name && !lib.elem name ["default.nix" "lib.nix"])
      (builtins.readDir ./.));
}
