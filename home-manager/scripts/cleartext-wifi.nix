{
  pkgs,
  helpers,
  scripts,
  ...
}: {
  cleartext-wifi = helpers.mkScript {
    name = "cleartext-wifi";
    runtimeInputs = [pkgs.networkmanager pkgs.gnused pkgs.coreutils];
    text = ''
      # Put NAME last so escaped `\:` colons inside SSIDs are preserved and unescaped cleanly
      CON_NAME=$(nmcli -t -f ACTIVE,TYPE,NAME connection show | sed -n 's/^yes:802-11-wireless://p' | sed 's/\\:/:/g; s/\\\\/\\/g' | head -n 1 || true)

      if [ -z "$CON_NAME" ]; then
        ${scripts.nixos-notify} -u low -n nix-mascot-with-antenna -e "󰤭 " "Not connected to any Wi-Fi"
      else
        # Get the password (PSK) for the connection
        # -s for secrets, -g for field
        PASSWORD=$(nmcli -s -g 802-11-wireless-security.psk connection show "$CON_NAME" 2>/dev/null || true)

        if [ -z "$PASSWORD" ]; then
          ${scripts.nixos-notify} -u low -n nix-mascot-with-antenna -e "󱛍  Name: $CON_NAME" "  Open or Passwordless"
        else
          ${scripts.nixos-notify} -u low -n nix-mascot-with-shield -e -t 20000 "󱛍  Name: $CON_NAME" "  PW: $PASSWORD" || true
          printf '%s' "$PASSWORD" | ${helpers.clipboard.copy}
          ${helpers.playSound "clipboard"}
        fi
      fi
    '';
  };
}
