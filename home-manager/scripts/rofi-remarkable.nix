{
  pkgs,
  lib,
  helpers,
  scripts,
  ...
}: let
  controller = pkgs.writers.writePython3 "rofi-remarkable-ctl" {
    flakeIgnore = ["E501" "W503"];
  } (builtins.readFile ./rofi-remarkable/controller.py);
in {
  rofi-remarkable = helpers.mkScript {
    name = "rofi-remarkable";
    text = ''
      export ROFI_REMARKABLE_CTL="${scripts.remarkable-ctl}"
      export ROFI_REMARKABLE_NOTIFY="${scripts.nixos-notify}"
      export ROFI_REMARKABLE_ROFI="${pkgs.rofi}/bin/rofi"
      export ROFI_REMARKABLE_GHOSTTY="${lib.getExe pkgs.ghostty}"
      export ROFI_REMARKABLE_YAZI="${pkgs.yazi}/bin/yazi"
      export ROFI_REMARKABLE_WL_PASTE="${pkgs.wl-clipboard}/bin/wl-paste"
      export ROFI_REMARKABLE_XDG_OPEN="${pkgs.xdg-utils}/bin/xdg-open"
      exec ${controller} "$@"
    '';
  };
}
