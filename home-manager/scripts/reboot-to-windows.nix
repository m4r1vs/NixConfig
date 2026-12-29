/*
The entry "Windows" of the power menu (modules/wayland-shell.nix), only with
`configured.limine.windowsPartUUID`: the next start is Windows, then a reboot.
Without the first there is no reboot, it would only come back here, and nothing is
closed for it. The menu notifies with the first line of the errors.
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
        echo "''${err:-Failed to set UEFI BootNext for Windows}" >&2
        exit 1
      fi
      exec ${scripts.graceful-run} ${pkgs.systemd}/bin/systemctl reboot
    '';
  };
}
