{
  pkgs,
  scripts,
  config,
  helpers,
  ...
}: {
  switch-kb-layout = helpers.mkScript {
    name = "switch-kb-layout";
    runtimeInputs = [pkgs.coreutils];
    text = ''

      ${
        if config.configured.hyprland.enable
        then
          /*
          bash
          */
          ''
            before=$(${pkgs.hyprland}/bin/hyprctl -j devices | ${pkgs.jq}/bin/jq -r '.keyboards[] | select(.main == true) | .active_keymap' || true)
            ${pkgs.hyprland}/bin/hyprctl switchxkblayout all next || true
            # Wait up to 0.5s for the layout to change
            for _ in {1..10}; do
              layMain=$(${pkgs.hyprland}/bin/hyprctl -j devices | ${pkgs.jq}/bin/jq -r '.keyboards[] | select(.main == true) | .active_keymap' || true)
              if [ "$layMain" != "$before" ]; then
                break
              fi
              sleep 0.05
            done

            ${scripts.nixos-notify} -u low -e -h string:synchronous:switch-kb-layout -t 1000 -i "${pkgs.papirus-icon-theme}/share/icons/Papirus/128x128/devices/input-keyboard.svg" "Switched Keyboard Layout to:" "$layMain"
          ''
        else
          /*
          bash
          */
          ''
            echo "Not Implemented"
            exit 3
          ''
      }
    '';
  };
}
