{
  pkgs,
  lib,
  config,
  systemArgs,
  scripts,
  helpers,
  ...
}: let
  hmCfg = config.home-manager.users.${systemArgs.username} or {};
  launchSteam = hmCfg.programs.configured.hyprland.gameMode.launchSteamBigPicture or true;
  launchSteamFlag = lib.optionalString launchSteam " --launch-steam";
in {
  xbox-controller-watch = helpers.mkScript {
    name = "xbox-controller-watch";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.systemd
    ];
    text =
      # bash
      ''
        disconnect_pid=""

        cancel_disconnect() {
          if [ -n "$disconnect_pid" ]; then
            kill "$disconnect_pid" 2>/dev/null || true
            wait "$disconnect_pid" 2>/dev/null || true
            disconnect_pid=""
          fi
        }

        trap cancel_disconnect EXIT INT TERM

        is_xbox_match() {
          local vendor="$1"
          local product="$2"
          local name="$3"
          local id_model="$4"
          local id_vendor="$5"

          # Microsoft vendor ID (045e in sysfs/ID_VENDOR_ID, or /45e/ / /045e/ in udev PRODUCT)
          if [ "''${vendor,,}" = "045e" ] || [ "''${vendor,,}" = "45e" ]; then
            return 0
          fi
          if [[ "''${product,,}" =~ ^[^/]+/0*45e/ ]]; then
            return 0
          fi
          if printf '%s\n%s\n%s\n' "$name" "$id_model" "$id_vendor" | grep -Eiq 'xbox|x-box'; then
            return 0
          fi
          return 1
        }

        is_xbox_js_syspath() {
          local raw_path="$1"
          [ -e "$raw_path" ] || return 1

          local syspath
          syspath=$(readlink -f "$raw_path" 2>/dev/null || printf '%s' "$raw_path")
          [ -d "$syspath" ] || return 1

          local props is_joy="" id_vendor_id="" product="" id_model="" id_vendor="" k="" v=""
          props=$(udevadm info --query=property --path="$syspath" 2>/dev/null || true)
          while IFS='=' read -r k v; do
            case "$k" in
              ID_INPUT_JOYSTICK) is_joy="$v" ;;
              ID_VENDOR_ID) id_vendor_id="$v" ;;
              PRODUCT) product="$v" ;;
              ID_MODEL) id_model="$v" ;;
              ID_VENDOR) id_vendor="$v" ;;
            esac
          done <<<"$props"

          if [ "$is_joy" != "1" ]; then
            return 1
          fi

          local sys_vendor="" sys_name=""
          if [ -r "$syspath/device/id/vendor" ]; then
            sys_vendor=$(<"$syspath/device/id/vendor")
          fi
          if [ -r "$syspath/device/name" ]; then
            sys_name=$(<"$syspath/device/name")
          fi

          is_xbox_match "''${id_vendor_id:-$sys_vendor}" "$product" "$sys_name" "$id_model" "$id_vendor"
        }

        has_xbox_controller() {
          local js
          for js in /sys/class/input/js*; do
            [ -e "$js" ] || continue
            if is_xbox_js_syspath "$js"; then
              return 0
            fi
          done
          return 1
        }

        on_connect() {
          cancel_disconnect
          "${scripts.game-mode}" on --source auto${launchSteamFlag} || true
        }

        on_disconnect() {
          cancel_disconnect
          (
            sleep 5
            if ! has_xbox_controller; then
              "${scripts.game-mode}" off --source auto || true
            fi
          ) &
          disconnect_pid="$!"
        }

        # Sync initial state if an Xbox controller is already connected at session start
        if has_xbox_controller; then
          on_connect
        fi

        ev_action=""
        ev_devpath=""
        ev_devname=""
        ev_is_joy=""
        ev_vendor_id=""
        ev_product=""
        ev_name=""
        ev_model=""
        ev_vendor=""

        process_event() {
          local is_js=0
          case "$ev_devname" in
            /dev/input/js[0-9]*) is_js=1 ;;
          esac
          case "$ev_devpath" in
            */js[0-9]*) is_js=1 ;;
          esac

          if [ "$is_js" -eq 1 ]; then
            case "$ev_action" in
              add)
                if is_xbox_js_syspath "/sys$ev_devpath" \
                  || { [ "$ev_is_joy" = "1" ] && is_xbox_match "$ev_vendor_id" "$ev_product" "$ev_name" "$ev_model" "$ev_vendor"; }; then
                  on_connect
                fi
                ;;
              remove)
                on_disconnect
                ;;
            esac
          fi

          ev_action=""
          ev_devpath=""
          ev_devname=""
          ev_is_joy=""
          ev_vendor_id=""
          ev_product=""
          ev_name=""
          ev_model=""
          ev_vendor=""
        }

        while IFS= read -r line; do
          if [ -z "$line" ]; then
            process_event
            continue
          fi
          case "$line" in
            ACTION=*) ev_action="''${line#ACTION=}" ;;
            DEVPATH=*) ev_devpath="''${line#DEVPATH=}" ;;
            DEVNAME=*) ev_devname="''${line#DEVNAME=}" ;;
            ID_INPUT_JOYSTICK=*) ev_is_joy="''${line#ID_INPUT_JOYSTICK=}" ;;
            ID_VENDOR_ID=*) ev_vendor_id="''${line#ID_VENDOR_ID=}" ;;
            PRODUCT=*) ev_product="''${line#PRODUCT=}" ;;
            NAME=*) ev_name="''${line#NAME=}" ;;
            ID_MODEL=*) ev_model="''${line#ID_MODEL=}" ;;
            ID_VENDOR=*) ev_vendor="''${line#ID_VENDOR=}" ;;
          esac
        done < <(udevadm monitor --udev --subsystem-match=input --property)
      '';
  };
}
