/*
The entry "Windows" of the power menu (modules/wayland-shell.nix), only with
`configured.limine.windowsPartUUID`: the next start is Windows, then a reboot.
Without the first there is no reboot, it would only come back here.
*/
{
  config,
  helpers,
  pkgs,
  scripts,
  ...
}: {
  reboot-to-windows = helpers.mkScript {
    name = "reboot-to-windows";
    text = ''
      # The sudo rule names exactly this path (nixos-modules/limine.nix)
      if ! err=$(/run/wrappers/bin/sudo -n ${config.configured.limine.windowsRebootHelper}/bin/set-windows-bootnext 2>&1); then
        ${scripts.nixos-notify} -u critical -t 6000 -e "Reboot into Windows" "''${err:-Failed to set UEFI BootNext for Windows}" || true
        exit 1
      fi
      exec ${pkgs.systemd}/bin/systemctl reboot
    '';
  };
}
