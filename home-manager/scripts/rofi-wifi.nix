{
  pkgs,
  helpers,
  scripts,
  ...
}: {
  rofi-wifi = helpers.mkScript {
    name = "rofi-wifi";
    runtimeInputs = with pkgs; [networkmanager rofi coreutils gnugrep gawk];
    text = ''
      ${helpers.rofiRows}

      # A failed notification or nmcli call never ends the menu early, and
      # cancelling rofi (exit 1) reads as an empty choice
      notify() {
          ${scripts.nixos-notify} -e -u low -n nix-mascot-with-antenna -t 3500 -h string:synchronous:rofi-wifi "$@" || true
      }

      notify_err() {
          ${scripts.nixos-notify} -e -u normal -n nix-mascot-panicked -t 4000 -h string:synchronous:rofi-wifi "$@" || true
      }

      # connect SSID COMMAND…
      connect() {
          if "''${@:2}"; then
              notify "Wi-Fi" "Connected to $1"
          else
              notify_err "Wi-Fi" "Failed to connect to $1"
          fi
      }

      # Lines of `strength connected security SSID` with tabs, one per SSID: the
      # connected access point or else the strongest, and the best SSID first
      networks() {
          nmcli -t -f IN-USE,SIGNAL,SECURITY,SSID device wifi list | gawk '
              # Only the SSID can contain colons, and nmcli escapes them
              match($0, /^([^:]*):([0-9]*):([^:]*):(.+)$/, field) {
                  ssid = gensub(/\\(.)/, "\\1", "g", field[4])
                  connected = field[1] == "*"
                  priority = connected ? 1000 : field[2] + 0
                  if (!(ssid in best) || priority > best[ssid]) {
                      best[ssid] = priority
                      security = field[3] ~ /^-*$/ ? "Open" : gensub(/ /, "/", "g", field[3])
                      line[ssid] = field[2] + 0 "\t" connected "\t" security "\t" ssid
                  }
              }
              END {
                  PROCINFO["sorted_in"] = "@val_num_desc"
                  for (ssid in best) print line[ssid]
              }
          ' || true
      }

      if [ "$(nmcli radio wifi || true)" = "disabled" ]; then
          ${helpers.rofiView "wifi-off"}
          chosen=$(rofi_row wifi-4 "Turn on" | rofi "''${rofi_view[@]}" -dmenu -i -no-custom -format i || true)
          [ "$chosen" = 0 ] || exit 0
          nmcli radio wifi on || true
          sleep 2
      fi

      notify "Scanning Wi-Fi..." "I'm going through all the frequencies!"

      # Rescan to get fresh list
      nmcli device wifi rescan >/dev/null 2>&1 || true

      strengths=()
      connections=()
      securities=()
      ssids=()
      while IFS=$'\t' read -r strength connected security ssid; do
          # The steps of the bars of nmcli
          strengths+=("$(((strength > 5) + (strength > 30) + (strength > 55) + (strength > 80)))")
          connections+=("$connected")
          securities+=("$security")
          ssids+=("$ssid")
      done < <(networks)

      rows() {
          local i name
          for i in "''${!ssids[@]}"; do
              name="''${ssids[i]//[[:cntrl:]]/ }"
              if [ "''${connections[i]}" = 1 ]; then
                  rofi_row "wifi-''${strengths[i]}" "$name" "Connected · ''${securities[i]}" active true
              else
                  rofi_row "wifi-''${strengths[i]}" "$name" "''${securities[i]}"
              fi
          done
          rofi_row wifi-off "Disable Wi-Fi" "" urgent true
      }

      case "''${#ssids[@]}" in
          0) status="No networks" ;;
          1) status="1 network" ;;
          *) status="''${#ssids[@]} networks" ;;
      esac

      ${helpers.rofiView "wifi"}
      chosen=$(rows | rofi "''${rofi_view[@]}" -dmenu -i -no-custom -format i -scroll-method 1 -p "$status" || true)
      [[ "$chosen" =~ ^[0-9]+$ ]] || exit 0

      if [ "$chosen" -eq "''${#ssids[@]}" ]; then
          nmcli radio wifi off || true
          exit 0
      fi

      ssid="''${ssids[chosen]}"
      if [ "''${connections[chosen]}" = 1 ]; then
          notify "Wi-Fi" "Already connected to $ssid"
      elif nmcli -t -e no -f NAME connection show | grep -Fx -- "$ssid" >/dev/null; then
          notify "Wi-Fi" "Connecting to known network: $ssid..."
          connect "$ssid" nmcli connection up id "$ssid"
      elif [[ "''${securities[chosen]}" =~ WPA|WEP ]]; then
          ${helpers.rofiView "wifi-password"}
          password=$(rofi "''${rofi_view[@]}" -dmenu -password -p "''${ssid//[[:cntrl:]]/ }" </dev/null || true)
          [ -n "$password" ] || exit 0
          notify "Wi-Fi" "Connecting to $ssid..."
          connect "$ssid" nmcli device wifi connect "$ssid" password "$password"
      else
          notify "Wi-Fi" "Connecting to open network: $ssid..."
          connect "$ssid" nmcli device wifi connect "$ssid"
      fi
    '';
  };
}
