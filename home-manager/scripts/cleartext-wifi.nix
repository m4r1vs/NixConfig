{
  pkgs,
  helpers,
  scripts,
  ...
}: {
  cleartext-wifi = helpers.mkScript {
    name = "cleartext-wifi";
    runtimeInputs = [pkgs.networkmanager pkgs.gnugrep pkgs.coreutils];
    text = ''
      # Get the name of the active Wi-Fi connection
      CON_NAME=$(nmcli -t -f ACTIVE,NAME,TYPE connection show | grep '^yes:.*:802-11-wireless' | cut -d: -f2 || true)

      if [ -z "$CON_NAME" ]; then
        ${scripts.nixos-notify} -u low -i ${../../assets/nix-flake/with-antenna.png} -e "󰤭 " "Not connected to any Wi-Fi"
      else
        # Get the password (PSK) for the connection
        # -s for secrets, -g for field
        PASSWORD=$(nmcli -s -g 802-11-wireless-security.psk connection show "$CON_NAME" 2>/dev/null || true)

        if [ -z "$PASSWORD" ]; then
          ${scripts.nixos-notify} -u low -i ${../../assets/nix-flake/with-antenna.png} -e "󱛍  Name: $CON_NAME" "  Open or Passwordless"
        else
          ${scripts.nixos-notify} -u low -i ${../../assets/nix-flake/with-shield.png} -e -t 20000 "󱛍  Name: $CON_NAME" "  PW: $PASSWORD" || true
          echo "$PASSWORD" | ${helpers.clipboard.copy}
          ${helpers.playSound "clipboard"}
        fi
      fi
    '';
  };
}
