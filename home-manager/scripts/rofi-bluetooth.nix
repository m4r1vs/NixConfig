{
  pkgs,
  scripts,
  helpers,
  ...
}: {
  # A script mode, so the menu stays open while its switches are used. rofi waits
  # for the script: what waits for a device runs on its own and closes the menu
  rofi-bluetooth = helpers.mkScript {
    name = "rofi-bluetooth";
    runtimeInputs = with pkgs; [bluez coreutils gnugrep gnused procps util-linux];
    text =
      # bash
      ''
        ${helpers.rofiPlaceholder}
        ${helpers.rofiRows}

        # It waits forever if bluetoothd does not run, and rofi with it
        bt() {
          timeout 2 bluetoothctl "$@" 2>/dev/null || true
        }

        # is FLAG TEXT, with the output of show or info
        is() {
          grep -q "^[[:space:]]*$1: yes" <<<"$2"
        }

        # menu PROMPT [SELECTION]: the index of a row, or nothing to stay
        # where it is
        menu() {
          printf '\000prompt\037%s\n' "$1"
          printf '\000no-custom\037true\n'
          # rofi reads this one before the next choice, and new-selection after
          # this one
          printf '\000keep-selection\037true\n'
          [ -z "''${2-}" ] || printf '\000new-selection\037%s\n' "$2"
        }

        # switch FLAG INFO TEXT_OF_SHOW [NAME]: a row for a flag of the controller
        switch() {
          if is "$1" "$3"; then
            rofi_row switch-on "''${4-$1}" "On" info "$2" active true
          else
            rofi_row switch-off "''${4-$1}" "Off" info "$2"
          fi
        }

        # The next ones take the output of info
        device_icon() {
          case "$(sed -n 's/^[[:space:]]*Icon: //p' <<<"$1")" in
            audio-headset | audio-headphones) echo headphones ;;
            audio-*) echo speaker ;;
            input-keyboard) echo keyboard ;;
            input-mouse | input-tablet) echo mouse ;;
            input-gaming) echo gamepad ;;
            phone) echo phone ;;
            computer) echo laptop ;;
            *) echo bluetooth ;;
          esac
        }

        device_battery() {
          sed -nE 's/.*Battery Percentage:.*\(([0-9]+)\).*/\1%/p' <<<"$1"
        }

        # A device can send any name
        device_name() {
          sed -n 's/^[[:space:]]*Alias: //p' <<<"$1" | tr -d '\000-\037\177'
        }

        # [MAC]: the device to select, or stay
        main_menu() {
          local controller selected="''${1-}"
          controller=$(bt show)
          if ! is Powered "$controller"; then
            ${helpers.rofiLayout "bluetooth-off"}
            menu "" 0
            rofi_row bluetooth "Turn on" "" info power-on
            return
          fi

          # Connected ones first, then bonded ones, then what a scan has found
          local connected bonded line mac name
          local -a macs=() known=() new=()
          local -A names=()
          connected=$(bt devices Connected)
          bonded=$(bt devices Bonded)
          while read -r line; do
            [[ "$line" =~ ^Device\ ([0-9A-Fa-f:]{17})\ ?(.*)$ ]] || continue
            mac="''${BASH_REMATCH[1]}"
            name=$(tr -d '\000-\037\177' <<<"''${BASH_REMATCH[2]}")
            names[$mac]="''${name:-$mac}"
            if [[ "$connected" == *"$mac"* ]]; then
              macs+=("$mac")
            elif [[ "$bonded" == *"$mac"* ]]; then
              known+=("$mac")
            else
              new+=("$mac")
            fi
          done < <(bt devices)

          local count="''${#macs[@]}"
          macs+=("''${known[@]}")

          # All at once, as each takes a moment
          local -A pipes=()
          local fd info battery
          for mac in "''${macs[@]}"; do
            exec {fd}< <(bt info "$mac")
            pipes[$mac]=$fd
          done

          local scanning=false index=0 i
          if is Discovering "$controller"; then scanning=true; fi
          for i in "''${!macs[@]}"; do
            if [ "''${macs[i]}" = "$selected" ]; then
              index=$i
              [ "$scanning" = false ] || index=$((i + 1))
            fi
          done

          [ "$selected" != stay ] || index=""
          ${helpers.rofiLayout "bluetooth"}
          [ "$count" -gt 0 ] || count=None
          menu "$count connected" "$index"

          # At the top, where it stays selected however many are found
          [ "$scanning" = false ] || rofi_row refresh "Show new devices" "Scanning…" info refresh urgent true

          for mac in "''${macs[@]}"; do
            fd="''${pipes[$mac]}"
            info=$(cat <&"$fd")
            exec {fd}<&-
            if [[ "$connected" == *"$mac"* ]]; then
              battery=$(device_battery "$info")
              if is Bonded "$info"; then
                rofi_row "$(device_icon "$info")" "''${names[$mac]}" "Connected''${battery:+ · $battery}" info "device:$mac" active true
              else
                rofi_row "$(device_icon "$info")" "''${names[$mac]}" "Connected · Unbonded" info "device:$mac" urgent true
              fi
            else
              rofi_row "$(device_icon "$info")" "''${names[$mac]}" "Paired" info "device:$mac"
            fi
          done
          for mac in "''${new[@]}"; do
            rofi_row bluetooth "''${names[$mac]}" "New" info "device:$mac"
          done

          switch Powered power-off "$controller" Power
          switch Discovering scan "$controller" Scan
          switch Pairable pairable "$controller"
          switch Discoverable discoverable "$controller"
        }

        # MAC [SELECTION]: connect, pair and trust a device
        device_menu() {
          local mac="$1" info name icon battery row text prop
          info=$(bt info "$mac")
          name=$(device_name "$info")
          icon=$(device_icon "$info")
          battery=$(device_battery "$info")

          ${helpers.rofiLayout "bluetooth-device"}
          set_placeholder "''${name:-$mac}"
          printf '\000theme\037textbox-icon { content: "%s"; }\n' "''${rofi_icons[$icon]}"
          menu "''${battery:+$battery · }$mac" "''${2-}"

          for row in "connect Connected Connected" "link Paired Bonded" "trusted Trusted Trusted"; do
            read -r icon text prop <<<"$row"
            if is "$prop" "$info"; then
              rofi_row "$icon" "$text" "On" info "$text:$mac" active true
            else
              rofi_row "$icon" "$text" "Off" info "$text:$mac"
            fi
          done
          rofi_row back "Back" "" info "back:$mac" urgent true
        }

        notify_err() {
          ${scripts.nixos-notify} -e -u normal -n nix-mascot-panicked -t 4000 -h string:synchronous:rofi-bluetooth "Bluetooth" "$1" || true
        }

        # Pair and store a persistent bond (BlueZ rejects HIDP for !bonded devices)
        ensure_bonded() {
          local mac="$1" info scan_pid i
          info=$(bt info "$mac")
          if is Bonded "$info"; then
            return 0
          fi
          # A bare connect can leave Paired: yes, Bonded: no, causing `pair` to
          # fail with org.bluez.Error.AlreadyExists until the stale entry is removed.
          if is Paired "$info"; then
            bluetoothctl remove "$mac" || return 1
            bluetoothctl scan on </dev/null >/dev/null 2>&1 &
            scan_pid=$!
            for i in {1..20}; do
              if [ -n "$(bt info "$mac")" ]; then break; fi
              sleep 0.3
            done
            kill "$scan_pid" 2>/dev/null || true
            wait "$scan_pid" 2>/dev/null || true
          fi
          timeout 30 bluetoothctl --agent NoInputNoOutput pair "$mac" || return 1
          is Bonded "$(bt info "$mac")" || return 1
          bluetoothctl trust "$mac" || true
        }

        # in_background ACTION MAC: for as long as the device takes
        in_background() {
          local action="$1" mac="$2" name
          name=$(device_name "$(bt info "$mac")")
          (
            case "$action" in
              disconnect)
                if ! timeout 15 bluetoothctl disconnect "$mac"; then
                  notify_err "Could not disconnect ''${name:-$mac}"
                fi
                ;;
              pair)
                if ! ensure_bonded "$mac"; then
                  notify_err "Could not pair with ''${name:-$mac}"
                fi
                ;;
              connect)
                if ! ensure_bonded "$mac"; then
                  notify_err "Could not pair with ''${name:-$mac}"
                elif ! is Connected "$(bt info "$mac")" && ! timeout 15 bluetoothctl connect "$mac"; then
                  notify_err "Could not connect to ''${name:-$mac}"
                fi
                ;;
            esac
          ) </dev/null >/dev/null 2>&1 &
        }

        # The controller needs a moment after it was blocked
        power_on() {
          local end=$((SECONDS + 3))
          if rfkill list bluetooth | grep 'blocked: yes' >/dev/null; then
            rfkill unblock bluetooth || true
          fi
          while [ "$SECONDS" -lt "$end" ]; do
            if [ -n "$(bt show)" ]; then
              bt power on >/dev/null
              if is Powered "$(bt show)"; then return; fi
            fi
            sleep 0.2
          done
        }

        # Runs until it is switched off
        scan_on() {
          local _
          bluetoothctl scan on </dev/null >/dev/null 2>&1 &
          for _ in {1..10}; do
            if is Discovering "$(bt show)"; then return; fi
            sleep 0.2
          done
        }

        action="''${ROFI_INFO:-}"
        mac="''${action#*:}"
        case "$action" in
          power-on)
            power_on
            main_menu
            ;;
          power-off)
            bt power off >/dev/null
            main_menu
            ;;
          scan)
            if is Discovering "$(bt show)"; then
              pkill -f "bluetoothctl scan on" || true
              bt scan off >/dev/null
            else
              scan_on
            fi
            main_menu
            ;;
          pairable | discoverable)
            if is "''${action^}" "$(bt show)"; then
              bt "$action" off >/dev/null
            else
              bt "$action" on >/dev/null
            fi
            main_menu stay
            ;;
          device:*) device_menu "$mac" 0 ;;
          back:*) main_menu "$mac" ;;
          Connected:*)
            info=$(bt info "$mac")
            if is Connected "$info" && is Bonded "$info"; then
              in_background disconnect "$mac"
            else
              in_background connect "$mac"
            fi
            ;;
          Paired:*)
            if is Bonded "$(bt info "$mac")"; then
              bt remove "$mac" >/dev/null
              main_menu
            else
              in_background pair "$mac"
            fi
            ;;
          Trusted:*)
            if is Trusted "$(bt info "$mac")"; then
              bt untrust "$mac" >/dev/null
            else
              bt trust "$mac" >/dev/null
            fi
            device_menu "$mac"
            ;;
          *) main_menu ;;
        esac
      '';
  };
}
