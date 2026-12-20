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
  gameModeCfg = hmCfg.programs.configured.hyprland.gameMode or {};
  autoTrigger = gameModeCfg.autoTriggerOnXboxController or false;
  notifyOnConnect = gameModeCfg.notifyOnControllerConnect or true;
  launchSteam = gameModeCfg.launchSteamBigPicture or true;
  launchSteamFlag = lib.optionalString launchSteam " --launch-steam";
in {
  controller-watch = helpers.mkScript {
    name = "controller-watch";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.systemd
    ];
    text =
      # bash
      ''
        ${lib.optionalString autoTrigger ''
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

            local props is_joy="" is_accel="" id_vendor_id="" product="" id_model="" id_vendor="" k="" v=""
            props=$(udevadm info --query=property --path="$syspath" 2>/dev/null || true)
            while IFS='=' read -r k v; do
              case "$k" in
                ID_INPUT_JOYSTICK) is_joy="$v" ;;
                ID_INPUT_ACCELEROMETER) is_accel="$v" ;;
                ID_VENDOR_ID) id_vendor_id="$v" ;;
                PRODUCT) product="$v" ;;
                ID_MODEL) id_model="$v" ;;
                ID_VENDOR) id_vendor="$v" ;;
              esac
            done <<<"$props"

            if [ "$is_joy" != "1" ] || [ "$is_accel" = "1" ]; then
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

          on_xbox_connect() {
            cancel_disconnect
            "${scripts.game-mode}" on --source auto${launchSteamFlag} || true
          }

          on_xbox_disconnect() {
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
            on_xbox_connect
          fi
        ''}

        ${lib.optionalString notifyOnConnect ''
          last_physical_connect_ts=0

          notify_connect() {
            local name="$1"
            (
              if "${scripts.game-mode}" status 2>/dev/null | grep -q '^active'; then
                "${scripts.nixos-notify}" -u low -n nix-mascot-gaming -e -t 6000 \
                  -h string:synchronous:controller-connect \
                  "Controller Connected" "$name" || true
              else
                local response=""
                response=$("${scripts.nixos-notify}" -u low -n nix-mascot-gaming -e -t 8000 \
                  -h string:synchronous:controller-connect \
                  --action="gamemode=Enable Game Mode" \
                  "Controller Connected" "$name" || true)
                if [ "$response" = "gamemode" ]; then
                  "${scripts.game-mode}" on --source manual || true
                fi
              fi
            ) </dev/null >/dev/null 2>&1 &
          }
        ''}

        strip_quotes() {
          local s="$1"
          s="''${s#\"}"
          s="''${s%\"}"
          printf '%s' "$s"
        }

        ev_action=""
        ev_devpath=""
        ev_devname=""
        ev_is_joy=""
        ev_is_accel=""
        ev_name=""
        ev_model=""
        ev_model_db=""
        ${lib.optionalString autoTrigger ''
          ev_vendor_id=""
          ev_product=""
          ev_vendor=""
        ''}

        handle_add() {
          local raw_path="/sys$ev_devpath"
          local syspath=""
          if [ -e "$raw_path" ]; then
            syspath=$(readlink -f "$raw_path" 2>/dev/null || printf '%s' "$raw_path")
          fi

          local is_joy="$ev_is_joy"
          local is_accel="$ev_is_accel"
          local id_model="$ev_model"
          local id_model_db="$ev_model_db"
          local sys_name=""
          ${lib.optionalString autoTrigger ''
          local id_vendor_id="$ev_vendor_id"
          local product="$ev_product"
          local id_vendor="$ev_vendor"
          local sys_vendor=""
        ''}

          if [ -n "$syspath" ] && [ -d "$syspath" ]; then
            local props="" k="" v=""
            props=$(udevadm info --query=property --path="$syspath" 2>/dev/null || true)
            while IFS='=' read -r k v; do
              case "$k" in
                ID_INPUT_JOYSTICK) is_joy="$v" ;;
                ID_INPUT_ACCELEROMETER) is_accel="$v" ;;
                ID_MODEL) id_model="$v" ;;
                ID_MODEL_FROM_DATABASE) id_model_db="$v" ;;
                ${lib.optionalString autoTrigger ''
          ID_VENDOR_ID) id_vendor_id="$v" ;;
          PRODUCT) product="$v" ;;
          ID_VENDOR) id_vendor="$v" ;;
        ''}
              esac
            done <<<"$props"

            if [ -r "$syspath/device/name" ]; then
              sys_name=$(<"$syspath/device/name")
            fi
            ${lib.optionalString autoTrigger ''
          if [ -r "$syspath/device/id/vendor" ]; then
            sys_vendor=$(<"$syspath/device/id/vendor")
          fi
        ''}
          fi

          if [ "$is_joy" != "1" ] || [ "$is_accel" = "1" ]; then
            return 0
          fi

          local controller_name=""
          if [ -n "$sys_name" ]; then
            controller_name=$(strip_quotes "$sys_name")
          elif [ -n "$ev_name" ]; then
            controller_name=$(strip_quotes "$ev_name")
          elif [ -n "$id_model_db" ]; then
            controller_name="$id_model_db"
          elif [ -n "$id_model" ]; then
            controller_name="''${id_model//_/ }"
          else
            controller_name="Game Controller"
          fi

          ${lib.optionalString notifyOnConnect ''
          # Virtual uinput gamepads (/devices/virtual/input/*, e.g. Steam Input's
          # "Microsoft X-Box 360 pad 0") often appear right after a physical USB or
          # Bluetooth (uhid) controller connects. Suppress that handoff duplicate,
          # while still notifying if a virtual pad appears on its own (e.g. a
          # wireless Steam Controller waking on an already-open Puck).
          local is_virtual=0
          case "''${syspath:-$raw_path}" in
            /sys/devices/virtual/input/*) is_virtual=1 ;;
          esac

          if [ "$is_virtual" -eq 0 ]; then
            last_physical_connect_ts=$EPOCHSECONDS
            notify_connect "$controller_name"
          elif [ $((EPOCHSECONDS - last_physical_connect_ts)) -gt 5 ]; then
            notify_connect "$controller_name"
          fi
        ''}

          ${lib.optionalString autoTrigger ''
          if is_xbox_match "''${id_vendor_id:-$sys_vendor}" "$product" "$controller_name" "$id_model" "$id_vendor"; then
            on_xbox_connect
          fi
        ''}
        }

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
                handle_add
                ;;
              ${lib.optionalString autoTrigger ''
          remove)
            on_xbox_disconnect
            ;;
        ''}
            esac
          fi

          ev_action=""
          ev_devpath=""
          ev_devname=""
          ev_is_joy=""
          ev_is_accel=""
          ev_name=""
          ev_model=""
          ev_model_db=""
          ${lib.optionalString autoTrigger ''
          ev_vendor_id=""
          ev_product=""
          ev_vendor=""
        ''}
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
            ID_INPUT_ACCELEROMETER=*) ev_is_accel="''${line#ID_INPUT_ACCELEROMETER=}" ;;
            NAME=*) ev_name="''${line#NAME=}" ;;
            ID_MODEL=*) ev_model="''${line#ID_MODEL=}" ;;
            ID_MODEL_FROM_DATABASE=*) ev_model_db="''${line#ID_MODEL_FROM_DATABASE=}" ;;
            ${lib.optionalString autoTrigger ''
          ID_VENDOR_ID=*) ev_vendor_id="''${line#ID_VENDOR_ID=}" ;;
          PRODUCT=*) ev_product="''${line#PRODUCT=}" ;;
          ID_VENDOR=*) ev_vendor="''${line#ID_VENDOR=}" ;;
        ''}
          esac
        done < <(udevadm monitor --udev --subsystem-match=input --property)
      '';
  };
}
