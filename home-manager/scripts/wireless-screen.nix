{
  pkgs,
  scripts,
  helpers,
  ...
}: {
  wireless-screen = helpers.mkScript {
    name = "wireless-screen";
    runtimeInputs = [
      pkgs.gnome-network-displays
      pkgs.hyprland
      pkgs.jq
      pkgs.procps
      pkgs.systemd
    ];
    text =
      # bash
      ''
        MON_NAME="Virtual-1"

        if hyprctl monitors -j 2>/dev/null | jq -e --arg m "$MON_NAME" 'any(.[]; .name == $m)' >/dev/null 2>&1; then
          pkill -x gnome-network-displays 2>/dev/null || true
          hyprctl output remove "$MON_NAME" >/dev/null
          if ! systemctl is-active --quiet firewall.service; then
            "${scripts.nixos-notify}" -u low -e -t 2500 "Removed $MON_NAME screen" "Re-enabling firewall..." || true
            if ! systemctl start firewall.service; then
              "${scripts.nixos-notify}" -u critical -e -t 4000 "Firewall still disabled" "Failed to start firewall.service" || true
            fi
          else
            "${scripts.nixos-notify}" -u low -e -t 2500 "Removed $MON_NAME screen" || true
          fi
          exit 0
        fi

        if ! OUTPUT="$(hyprctl output create headless "$MON_NAME" 2>&1)"; then
          "${scripts.nixos-notify}" -u critical -e -t 3000 "Failed to create $MON_NAME screen" "$OUTPUT" || true
          exit 1
        fi

        if systemctl is-active --quiet firewall.service; then
          "${scripts.nixos-notify}" -u low -e -t 2500 "Disabling firewall for casting..." "Authenticate if prompted" || true
          if ! systemctl stop firewall.service; then
            "${scripts.nixos-notify}" -u normal -e -t 3000 "Firewall kept enabled" "Wireless display discovery may be blocked" || true
          fi
        fi

        gnome-network-displays </dev/null >/dev/null 2>&1 &

        RESPONSE="$("${scripts.nixos-notify}" -u low -e -t 6000 \
          --action="FHD=1080p" \
          --action="WQHD=1440p" \
          --action="UHD=2160p" \
          "Created Screen: $MON_NAME (3024×1890@60Hz, 1.5×)" \
          "Pick a different resolution at 1× scale:" || true)"

        case "$RESPONSE" in
          *FHD*)
            hyprctl eval "hl.monitor({ output = \"$MON_NAME\", mode = \"1920x1080@60\", position = \"auto\", scale = 1 })" >/dev/null
            ;;
          *WQHD*)
            hyprctl eval "hl.monitor({ output = \"$MON_NAME\", mode = \"2560x1440@60\", position = \"auto\", scale = 1 })" >/dev/null
            ;;
          *UHD*)
            hyprctl eval "hl.monitor({ output = \"$MON_NAME\", mode = \"3840x2160@60\", position = \"auto\", scale = 1 })" >/dev/null
            ;;
        esac
      '';
  };
}
