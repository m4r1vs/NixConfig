{
  pkgs,
  helpers,
  ...
}: {
  toggle-zen = helpers.mkScript {
    name = "toggle-zen";
    runtimeInputs = [pkgs.coreutils pkgs.systemd];
    text = ''
      STATE="''${XDG_RUNTIME_DIR:-/tmp}/zen-mode-active"
      if [ -e "$STATE" ]; then
        systemctl --user start waybar.service || true
        rm -f "$STATE"
        ${pkgs.swaynotificationcenter}/bin/swaync-client --dnd-off
      else
        touch "$STATE"
        systemctl --user stop waybar.service || true
        ${pkgs.swaynotificationcenter}/bin/swaync-client --dnd-on
      fi
    '';
  };
}
