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
      export ROFI_REMARKABLE_ICON_NOTEBOOK="${../../assets/nix-flake/with-notebook.png}"
      export ROFI_REMARKABLE_ICON_PANICKED="${../../assets/nix-flake/panicked.png}"
      export ROFI_REMARKABLE_ROFI="${pkgs.rofi}/bin/rofi"
      export ROFI_REMARKABLE_GHOSTTY="${lib.getExe pkgs.ghostty}"
      export ROFI_REMARKABLE_YAZI="${pkgs.yazi}/bin/yazi"
      export ROFI_REMARKABLE_CLIPBOARD_PASTE=${lib.escapeShellArg helpers.clipboard.paste}
      export ROFI_REMARKABLE_OPEN=${lib.escapeShellArg helpers.openUrl}
      exec ${controller} "$@"
    '';
  };
}
