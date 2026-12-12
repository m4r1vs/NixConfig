{
  pkgs,
  scripts,
  helpers,
  ...
}: {
  wireless-screen = helpers.mkScript {
    name = "wireless-screen";
    runtimeInputs = [
      pkgs.coreutils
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
        STATE_DIR="''${XDG_RUNTIME_DIR:-/tmp}/wireless-screen"
        # Set while a watcher waits for gnome-network-displays to exit
        WATCHER_PID_FILE="$STATE_DIR/watcher.pid"
        # The process name (comm) is cut to 15 characters (".gnome-network-"
        # for the wrapped binary), so `pkill -x` can't match it. Match argv[0]
        # instead: anchored so it can't hit this script, `bash -c ...` or the
        # separate gnome-network-displays-daemon.
        GND_PATTERN='^([^ ]*/)?\.?gnome-network-displays(-wrapped)?( |$)'

        restore_firewall() {
          systemctl is-active --quiet firewall.service && return 0
          "${scripts.nixos-notify}" -u low -i "${../../assets/nix-flake/with-shield.png}" -e -t 2500 "Re-enabling firewall..." || true
          if ! systemctl start firewall.service; then
            "${scripts.nixos-notify}" -u critical -i "${../../assets/nix-flake/panicked.png}" -e -t 4000 "Firewall still disabled" "Failed to start firewall.service" || true
            return 1
          fi
        }

        watcher_alive() {
          local pid
          pid="$(cat "$WATCHER_PID_FILE" 2>/dev/null)" || return 1
          [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null
        }

        if hyprctl monitors -j 2>/dev/null | jq -e --arg m "$MON_NAME" 'any(.[]; .name == $m)' >/dev/null 2>&1; then
          KILLED=0
          if pkill -f "$GND_PATTERN" 2>/dev/null; then
            KILLED=1
          fi
          hyprctl output remove "$MON_NAME" >/dev/null || true
          "${scripts.nixos-notify}" -u low -i "${../../assets/nix-flake/with-monitor.png}" -e -t 2500 "Removed $MON_NAME screen" || true
          # Once gnome-network-displays was killed, its live watcher re-enables the
          # firewall itself; otherwise step in here, so there is one prompt.
          if [ "$KILLED" != 1 ] || ! watcher_alive; then
            restore_firewall || true
          fi
          exit 0
        fi

        if ! OUTPUT="$(hyprctl output create headless "$MON_NAME" 2>&1)"; then
          "${scripts.nixos-notify}" -u critical -i "${../../assets/nix-flake/panicked.png}" -e -t 3000 "Failed to create $MON_NAME screen" "$OUTPUT" || true
          exit 1
        fi

        # Until the watcher below owns it, a failure turns the firewall back on
        trap 'restore_firewall || true' EXIT

        if systemctl is-active --quiet firewall.service; then
          "${scripts.nixos-notify}" -u low -i "${../../assets/nix-flake/with-shield.png}" -e -t 2500 "Disabling firewall for casting..." "Authenticate if prompted" || true
          if ! systemctl stop firewall.service; then
            "${scripts.nixos-notify}" -u normal -i "${../../assets/nix-flake/with-shield.png}" -e -t 3000 "Firewall kept enabled" "Wireless display discovery may be blocked" || true
          fi
        fi

        # Watcher: runs gnome-network-displays and re-enables the firewall as soon
        # as it exits, whether it is closed, killed by toggling off, or crashes.
        mkdir -p "$STATE_DIR"
        (
          trap - EXIT
          gnome-network-displays || true
          restore_firewall || true
          rm -f "$WATCHER_PID_FILE"
        ) </dev/null >/dev/null 2>&1 &
        echo "$!" >"$WATCHER_PID_FILE"
        trap - EXIT

        RESPONSE="$("${scripts.nixos-notify}" -u low -i "${../../assets/nix-flake/with-monitor.png}" -e -t 6000 \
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
