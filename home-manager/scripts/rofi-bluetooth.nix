{
  pkgs,
  lib,
  ...
}: {
  rofi-bluetooth = pkgs.writeShellScript "rofi-bluetooth" ''
    export PATH=${lib.makeBinPath (with pkgs; [bluez util-linux procps coreutils gnugrep gnused])}:$PATH

    pango_escape() {
        printf '%s' "$1" | tr '\r\n' '  ' | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'
    }

    divider=""
    goback="󰌍 Back"

    # Checks if bluetooth controller is powered on
    power_on() {
        if bluetoothctl show | grep -q "Powered: yes"; then
            return 0
        else
            return 1
        fi
    }

    # Toggles power state
    toggle_power() {
        if power_on; then
            bluetoothctl power off
            show_menu
        else
            if rfkill list bluetooth | grep -q 'blocked: yes'; then
                rfkill unblock bluetooth && sleep 3
            fi
            bluetoothctl power on
            show_menu
        fi
    }

    # Checks if controller is scanning for new devices
    scan_on() {
        if bluetoothctl show | grep -q "Discovering: yes"; then
            echo "󰄳 Scan"
            return 0
        else
            echo "󰄰 Scan"
            return 1
        fi
    }

    # Toggles scanning state
    toggle_scan() {
        if scan_on; then
            pkill -f "bluetoothctl scan on"
            bluetoothctl scan off
            show_menu
        else
            bluetoothctl scan on &
            echo "Scanning..."
            sleep 5
            show_menu
        fi
    }

    # Checks if controller is able to pair to devices
    pairable_on() {
        if bluetoothctl show | grep -q "Pairable: yes"; then
            echo "󰄳 Pairable"
            return 0
        else
            echo "󰄰 Pairable"
            return 1
        fi
    }

    # Toggles pairable state
    toggle_pairable() {
        if pairable_on; then
            bluetoothctl pairable off
            show_menu
        else
            bluetoothctl pairable on
            show_menu
        fi
    }

    # Checks if controller is discoverable by other devices
    discoverable_on() {
        if bluetoothctl show | grep -q "Discoverable: yes"; then
            echo "󰄳 Discoverable"
            return 0
        else
            echo "󰄰 Discoverable"
            return 1
        fi
    }

    # Toggles discoverable state
    toggle_discoverable() {
        if discoverable_on; then
            bluetoothctl discoverable off
            show_menu
        else
            bluetoothctl discoverable on
            show_menu
        fi
    }

    # Checks if a device is connected
    device_connected() {
        device_info=$(bluetoothctl info "$1")
        if echo "$device_info" | grep -q "Connected: yes"; then
            return 0
        else
            return 1
        fi
    }

    # Toggles device connection
    toggle_connection() {
        if device_connected "$1"; then
            bluetoothctl disconnect "$1"
        else
            bluetoothctl connect "$1"
        fi
    }

    # Checks if a device is paired
    device_paired() {
        device_info=$(bluetoothctl info "$1")
        if echo "$device_info" | grep -q "Paired: yes"; then
            echo "󰄳 Paired"
            return 0
        else
            echo "󰄰 Paired"
            return 1
        fi
    }

    # Toggles device paired state
    toggle_paired() {
        if device_paired "$1"; then
            bluetoothctl remove "$1"
            device_menu "$device"
        else
            bluetoothctl pair "$1"
            device_menu "$device"
        fi
    }

    # Checks if a device is trusted
    device_trusted() {
        device_info=$(bluetoothctl info "$1")
        if echo "$device_info" | grep -q "Trusted: yes"; then
            echo "󰄳 Trusted"
            return 0
        else
            echo "󰄰 Trusted"
            return 1
        fi
    }

    # Toggles device connection
    toggle_trust() {
        if device_trusted "$1"; then
            bluetoothctl untrust "$1"
            device_menu "$device"
        else
            bluetoothctl trust "$1"
            device_menu "$device"
        fi
    }

    # A submenu for a specific device that allows connecting, pairing, and trusting
    device_menu() {
        device=$1

        # Get device name and mac address
        device_name=$(echo "$device" | cut -d ' ' -f 3-)
        mac=$(echo "$device" | cut -d ' ' -f 2)

        # Build options and status banner
        device_info=$(bluetoothctl info "$mac")
        if echo "$device_info" | grep -q "Connected: yes"; then
            connected="󰄳 Connected"
            conn_status="Connected"
        else
            connected="󰄰 Connected"
            conn_status="Disconnected"
        fi
        bat_pct=$(echo "$device_info" | sed -nE 's/.*Battery Percentage:.*\(([0-9]+)\).*/\1/p' | head -n 1)
        device_mesg="$device_name • $conn_status''${bat_pct:+ • ''${bat_pct}%} • $mac"
        paired=$(device_paired "$mac")
        trusted=$(device_trusted "$mac")
        options=$(printf '%s\n' "$connected" "$paired" "$trusted" "$goback" "󰈆 Exit")

        # Open rofi menu, read chosen option
        chosen="$(printf '%s\n' "$options" | $rofi_command -dmenu -i -mesg "$(pango_escape "$device_mesg")" -theme-str "entry{placeholder:\"󰂯 Device actions...\";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 22;}mainbox{padding: 40% 38%;}")"
        # Match chosen option to command
        case "$chosen" in
            "" | "$divider")
                echo "No option chosen."
                ;;
            "$connected")
                toggle_connection "$mac"
                ;;
            "$paired")
                toggle_paired "$mac"
                ;;
            "$trusted")
                toggle_trust "$mac"
                ;;
            "$goback")
                show_menu
                ;;
        esac
    }

    # Opens a rofi menu with current bluetooth status and options to connect
    show_menu() {
        # Get menu options
        if power_on; then
            power="󰄳 Power"

            # Human-readable names of devices, one per line
            # If scan is off, will only list paired devices
            devices=$(bluetoothctl devices | grep Device | cut -d ' ' -f 3-)

            # Get controller flags
            scan=$(scan_on)
            pairable=$(pairable_on)
            discoverable=$(discoverable_on)

            # Options passed to rofi
            if [ -n "$devices" ]; then
                options=$(printf '%s\n' "$devices" "$power" "$scan" "$pairable" "$discoverable" "󰈆 Exit")
            else
                options=$(printf '%s\n' "$power" "$scan" "$pairable" "$discoverable" "󰈆 Exit")
            fi

            connected_devs=$(bluetoothctl devices Connected 2>/dev/null | cut -d ' ' -f 3-)
            connected_count=$(printf '%s\n' "$connected_devs" | grep -c . || true)
            if [ "$connected_count" -eq 1 ]; then
                menu_mesg="Bluetooth: On • Connected: $(printf '%s\n' "$connected_devs" | head -n 1)"
            elif [ "$connected_count" -gt 1 ]; then
                menu_mesg="Bluetooth: On • $connected_count connected"
            else
                menu_mesg="Bluetooth: On • No devices connected"
            fi
            if bluetoothctl show | grep -q "Discovering: yes"; then
                menu_mesg="$menu_mesg • Scanning"
            fi
        else
            power="󰄰 Power"
            options=$(printf '%s\n' "$power" "󰈆 Exit")
            menu_mesg="Bluetooth: Off"
        fi

        # Open rofi menu, read chosen option
        chosen="$(printf '%s\n' "$options" | $rofi_command -dmenu -i -mesg "$(pango_escape "$menu_mesg")" -theme-str "entry{placeholder:\"󰂯 Select Device or Action...\";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 22;}mainbox{padding: 36% 38%;}")"
        # Match chosen option to command
        case "$chosen" in
            "" | "$divider")
                echo "No option chosen."
                ;;
            "$power")
                toggle_power
                ;;
            "$scan")
                toggle_scan
                ;;
            "$discoverable")
                toggle_discoverable
                ;;
            "$pairable")
                toggle_pairable
                ;;
            *)
                device=""
                while IFS= read -r line; do
                    case "$line" in
                        "Device "*)
                            if [ "''${line#Device * }" = "$chosen" ]; then
                                device="$line"
                                break
                            fi
                            ;;
                    esac
                done < <(bluetoothctl devices)
                # Open a submenu if a device is selected
                if [[ -n "$device" ]]; then device_menu "$device"; fi
                ;;
        esac
    }

    # Rofi command to pipe into, can add any options here
    rofi_command="${pkgs.rofi}/bin/rofi"

    show_menu
  '';
}
