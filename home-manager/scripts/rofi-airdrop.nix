{
  pkgs,
  helpers,
  scripts,
  systemArgs,
  ...
}: let
  controller = pkgs.writers.writePython3 "rofi-airdrop-ctl" {
    flakeIgnore = ["E501" "W503"];
  } (builtins.readFile ./rofi-airdrop/controller.py);
in {
  rofi-airdrop = helpers.mkScript {
    name = "rofi-airdrop";
    text = ''
      export ROFI_AIRDROP_OWLY="${pkgs.owly}/bin/owly"
      export ROFI_AIRDROP_NOTIFY="${scripts.nixos-notify}"
      export ROFI_AIRDROP_ICON_ANTENNA="nix-mascot-with-antenna"
      export ROFI_AIRDROP_ICON_SENDING="nix-mascot-sending"
      export ROFI_AIRDROP_ICON_CONFUSED="nix-mascot-confused"
      export ROFI_AIRDROP_ICON_PANICKED="nix-mascot-panicked"
      export ROFI_AIRDROP_ROFI="${pkgs.rofi}/bin/rofi"
      export ROFI_AIRDROP_GHOSTTY="${pkgs.ghostty}/bin/ghostty"
      export ROFI_AIRDROP_YAZI="${pkgs.yazi}/bin/yazi"
      export ROFI_AIRDROP_WL_COPY="${pkgs.wl-clipboard}/bin/wl-copy"
      export ROFI_AIRDROP_WL_PASTE="${pkgs.wl-clipboard}/bin/wl-paste"
      export ROFI_AIRDROP_XDG_OPEN="${pkgs.xdg-utils}/bin/xdg-open"
      export ROFI_AIRDROP_IP="${pkgs.iproute2}/bin/ip"
      export ROFI_AIRDROP_DEFAULT_DEVICE_NAME="${systemArgs.hostname}"
      exec ${controller} "$@"
    '';
  };
}
