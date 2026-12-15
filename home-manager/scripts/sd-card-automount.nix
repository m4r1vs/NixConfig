{
  pkgs,
  lib,
  helpers,
  scripts,
  ...
}: let
  handler = pkgs.writers.writePython3 "sd-card-automount-handler" {
    flakeIgnore = ["E501" "W503"];
  } (builtins.readFile ./sd-card-automount/handler.py);
in {
  sd-card-automount = helpers.mkScript {
    name = "sd-card-automount";
    text = ''
      export SD_AUTOMOUNT_UDEVADM="${pkgs.systemd}/bin/udevadm"
      export SD_AUTOMOUNT_UDISKSCTL="${pkgs.udisks}/bin/udisksctl"
      export SD_AUTOMOUNT_SYSTEMCTL="${pkgs.systemd}/bin/systemctl"
      export SD_AUTOMOUNT_SYSTEMD_RUN="${pkgs.systemd}/bin/systemd-run"
      export SD_AUTOMOUNT_HYPRCTL="${pkgs.hyprland}/bin/hyprctl"
      export SD_AUTOMOUNT_NOTIFY="${scripts.nixos-notify}"
      export SD_AUTOMOUNT_GHOSTTY="${lib.getExe pkgs.ghostty}"
      export SD_AUTOMOUNT_YAZI="${pkgs.yazi}/bin/yazi"
      export SD_AUTOMOUNT_FILE="${pkgs.file}/bin/file"
      export SD_AUTOMOUNT_MIME_GLOBS2="${pkgs.shared-mime-info}/share/mime/globs2"
      export SD_AUTOMOUNT_ICON_NORMAL="nix-mascot-with-packages"
      export SD_AUTOMOUNT_ICON_PANICKED="nix-mascot-panicked"
      exec ${handler} "$@"
    '';
  };
}
