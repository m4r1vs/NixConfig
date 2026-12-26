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
      export ROFI_REMARKABLE_ICONS=${lib.escapeShellArg (builtins.toJSON helpers.rofiIcons)}
      export ROFI_REMARKABLE_HINT=${lib.escapeShellArg (helpers.rofiHintSpan "%s")}
      export ROFI_REMARKABLE_ICON_NOTEBOOK="nix-mascot-with-notebook"
      export ROFI_REMARKABLE_ICON_SENDING="nix-mascot-sending"
      export ROFI_REMARKABLE_ICON_CONFUSED="nix-mascot-confused"
      export ROFI_REMARKABLE_ICON_PANICKED="nix-mascot-panicked"
      export ROFI_REMARKABLE_ROFI="${pkgs.rofi}/bin/rofi"
      export ROFI_REMARKABLE_GHOSTTY="${lib.getExe pkgs.ghostty}"
      export ROFI_REMARKABLE_YAZI="${pkgs.yazi}/bin/yazi"
      export ROFI_REMARKABLE_CLIPBOARD_PASTE=${lib.escapeShellArg helpers.clipboard.paste}
      export ROFI_REMARKABLE_OPEN=${lib.escapeShellArg helpers.openUrl}
      exec ${controller} "$@"
    '';
  };
}
