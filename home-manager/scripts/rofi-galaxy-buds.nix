{
  pkgs,
  scripts,
  helpers,
  ...
}: {
  rofi-galaxy-buds = helpers.mkScript {
    name = "rofi-galaxy-buds";
    runtimeInputs = [
      pkgs.bluez
      pkgs.coreutils
      pkgs.gawk
      pkgs.gnugrep
      pkgs.gnused
      pkgs.jq
      pkgs.pipewire
      pkgs.rofi
      pkgs.systemd
      pkgs.wireplumber
    ];
    text =
      # bash
      ''
        ${helpers.rofiPlaceholder}
        ${helpers.rofiRows}

        default_mac="8C:A3:EC:E5:8C:99"
        gbc="${pkgs.galaxy-buds-client}/bin/GalaxyBudsClient"
        icon_headphones="nix-mascot-with-headphones"
        icon_panicked="nix-mascot-panicked"

        notify() {
          local urgency="$1"
          local timeout_ms="$2"
          local summary="$3"
          local body="$4"
          local icon="''${5:-$icon_headphones}"
          ${scripts.nixos-notify} -u "$urgency" -e -t "$timeout_ms" -n "$icon" -h string:synchronous:connect-galaxy-buds "$summary" "$body"
        }

        icon_for_action() {
          case "$1" in
            *Anc*|*NoiseControl*|*Nc*) echo noise-control ;;
            *Ambient*) echo volume ;;
            *Equalizer*|*Eq*) echo equalizer ;;
            *Touch*|*Lock*) echo touch ;;
            *Conversation*|*Voice*) echo voice ;;
            *Find*) echo find ;;
            *Pair*) echo bluetooth ;;
            *Battery*|*Popup*) echo battery ;;
            *Play*|*Pause*|*Media*) echo play-pause ;;
            *) echo headphones ;;
          esac
        }

        humanize_action() {
          printf '%s' "$1" | sed -E 's/([a-z0-9])([A-Z])/\1 \2/g'
        }

        # Locate Buds MAC & Bluetooth status
        devices=$(bluetoothctl devices 2>/dev/null || true)
        mac=""
        if printf '%s\n' "$devices" | grep -qi "^Device ''${default_mac} "; then
          mac="$default_mac"
        else
          mac=$(printf '%s\n' "$devices" | awk 'tolower($0) ~ /buds/ { print $2; exit }')
        fi

        dev_name="Galaxy Buds"
        connected=false
        bt_battery=""
        if [ -n "$mac" ]; then
          dev_info=$(bluetoothctl info "$mac" 2>/dev/null || true)
          alias_name=$(printf '%s\n' "$dev_info" | awk -F': ' '/^[[:space:]]*Alias:/ { print $2; exit }')
          dev_name="''${alias_name:-$dev_name}"
          if printf '%s\n' "$dev_info" | grep -q 'Connected: yes'; then
            connected=true
          fi
          bt_battery=$(printf '%s\n' "$dev_info" | sed -n 's/.*Battery Percentage:.*(\([0-9]*\)).*/\1/p' | head -n 1)
        fi

        # PipeWire status (active codec + whether Buds are already default audio)
        pw_json="[]"
        device_id=""
        cur_profile=""
        cur_codec=""
        is_default_audio=false
        if [ "$connected" = "true" ] && [ -n "$mac" ]; then
          pw_json=$(pw-dump 2>/dev/null || echo '[]')
          device_id=$(printf '%s' "$pw_json" | jq -r --arg mac "$mac" '
            [ .[]
              | select(.type == "PipeWire:Interface:Device"
                       and ((.info.props["api.bluez5.address"] // "") | ascii_downcase) == ($mac | ascii_downcase))
            ][0].id // empty
          ')
          if [ -n "$device_id" ]; then
            cur_profile=$(printf '%s' "$pw_json" | jq -r --argjson id "$device_id" '
              [ .[] | select(.id == $id) ][0].info.params.Profile[0].name // ""
            ')
            profile_desc=$(printf '%s' "$pw_json" | jq -r --argjson id "$device_id" '
              [ .[] | select(.id == $id) ][0].info.params.Profile[0].description // ""
            ')
            cur_codec=$(printf '%s' "$profile_desc" | sed -n 's/.*codec \([^)]*\)).*/\1/p')

            sink_name=$(printf '%s' "$pw_json" | jq -r --arg id "$device_id" '
              [ .[]
                | select(.type == "PipeWire:Interface:Node"
                         and ((.info.props["device.id"] // "") | tostring) == $id
                         and .info.props["media.class"] == "Audio/Sink")
              ][0].info.props["node.name"] // empty
            ')
            default_sink=$(pw-metadata -n default 0 default.audio.sink 2>/dev/null | sed -n 's/.*"name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)
            if [ -n "$sink_name" ] && [ "$sink_name" = "$default_sink" ]; then
              is_default_audio=true
            fi
          fi
        fi

        # Check GalaxyBudsClient D-Bus IPC (fast ~2ms check before invoking .NET CLI)
        gbc_running=false
        gbc_connected=false
        gbc_battery=()
        gbc_actions=""
        if busctl --user status me.timschneeberger.GalaxyBudsClient >/dev/null 2>&1; then
          gbc_running=true
          gbc_dev_json=$(timeout 2 "$gbc" device --get-all --json 2>/dev/null || true)
          if [ -n "$gbc_dev_json" ] && printf '%s' "$gbc_dev_json" | jq -e 'type == "object"' >/dev/null 2>&1; then
            gbc_connected=true
            mapfile -t gbc_battery < <(printf '%s' "$gbc_dev_json" | jq -r '
              def charge(k; name): if (.[k] | type) == "number" and .[k] > 0 and .[k] <= 100 then "\(.[k]) \(name)" else empty end;
              charge("BatteryLeft"; "Left"), charge("BatteryRight"; "Right"), charge("BatteryCase"; "Case")
            ')
          fi
          if [ "$connected" = "true" ] || [ "$gbc_connected" = "true" ]; then
            gbc_actions=$(timeout 2 "$gbc" action --list 2>/dev/null || true)
          fi
        fi

        # The battery of the buds as big numbers above the list, or that of
        # Bluetooth in the search field
        status="$cur_codec"
        battery=""
        if [ "$connected" = "false" ]; then
          status="Disconnected"
        elif [ "''${#gbc_battery[@]}" -gt 0 ]; then
          for charge in "''${gbc_battery[@]}"; do
            battery+="''${battery:+<span size='30pt'> </span>}<span size='30pt' weight='bold'>''${charge%% *}%</span> ''${charge#* }"
          done
        elif [ -n "$bt_battery" ]; then
          status="''${bt_battery}%''${cur_codec:+ · $cur_codec}"
        fi

        # The rows, and what each does: Connect/Disconnect is ALWAYS first for
        # instant quick-connect
        icons=()
        texts=()
        hints=()
        actions=()
        add() {
          icons+=("$1")
          texts+=("$2")
          hints+=("$3")
          actions+=("$4")
        }

        if [ "$connected" = "false" ]; then
          add connect "Connect" "" connect
        elif [ "$is_default_audio" = "false" ]; then
          add connect "Connect and switch audio" "" connect
          add disconnect "Disconnect" "" disconnect
        else
          add disconnect "Disconnect" "" disconnect
        fi

        # Append live GalaxyBudsClient actions when running and connected
        has_battery_popup=false
        declare -A seen=()
        if [ "$gbc_running" = "true" ] && [ -n "$gbc_actions" ]; then
          while IFS= read -r line; do
            # Trim leading/trailing whitespace
            trimmed=$(printf '%s' "$line" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
            [ -z "$trimmed" ] && continue
            # Skip banners, headers, and error/log lines
            case "$trimmed" in
              GalaxyBudsClient*|Copyright*|error:*|\[*|Available*|Usage:*|-*) continue ;;
            esac

            action_id=""
            action_desc=""
            if [[ "$trimmed" =~ ^([A-Za-z][A-Za-z0-9_]+)[[:space:]]*[:|-][[:space:]]*(.+)$ ]]; then
              action_id="''${BASH_REMATCH[1]}"
              action_desc="''${BASH_REMATCH[2]}"
            elif [[ "$trimmed" =~ ^([A-Za-z][A-Za-z0-9_]+)[[:space:]]{2,}(.+)$ ]]; then
              action_id="''${BASH_REMATCH[1]}"
              action_desc="''${BASH_REMATCH[2]}"
            elif [[ "$trimmed" =~ ^([A-Za-z][A-Za-z0-9_]+)$ ]]; then
              action_id="''${BASH_REMATCH[1]}"
              action_desc=$(humanize_action "$action_id")
            else
              continue
            fi

            # Skip actions already handled directly by our menu
            case "$action_id" in
              None|Connect|Disconnect|ToggleManagerVisibility|ToggleVisibility)
                continue
                ;;
              ShowBatteryPopup|DisplayBatteryPopup)
                has_battery_popup=true
                ;;
            esac

            if [ -z "''${seen[$action_desc]+x}" ]; then
              seen["$action_desc"]=1
              add "$(icon_for_action "$action_id")" "$action_desc" "" "run $action_id"
            fi
          done <<< "$gbc_actions"
        fi

        if [ "$gbc_running" = "true" ] && [ "$gbc_connected" = "true" ] && [ "$has_battery_popup" = "false" ]; then
          add battery "Show battery popup" "" battery-popup
        fi

        if [ "$connected" = "true" ] && [ -n "$device_id" ]; then
          add speaker "Switch audio codec" "$cur_codec" codec
        fi

        add settings "Open GalaxyBudsClient" "" open
        if [ "$gbc_running" = "false" ]; then
          add start "Start in the tray" "GalaxyBudsClient" tray
        fi

        rows() {
          local i
          for i in "''${!texts[@]}"; do
            rofi_row "''${icons[i]}" "''${texts[i]}" "''${hints[i]}"
          done
        }

        if [ -n "$battery" ]; then
          ${helpers.rofiView "buds-battery"}
          rofi_view+=(-mesg "$battery")
        elif [ "$connected" = "true" ] || [ "$gbc_connected" = "true" ]; then
          ${helpers.rofiView "buds"}
        else
          # Buttons, where the name of the app is too long
          texts[1]="Open app"
          hints=("" "" "")
          if [ "''${#texts[@]}" -eq 3 ]; then
            texts[2]="Start in tray"
            ${helpers.rofiView "buds-off"}
          else
            ${helpers.rofiView "buds-off-app"}
          fi
        fi
        rofi_view+=(-theme-str "entry { placeholder: \"$(rasi_escape "''${dev_name//[[:cntrl:]]/ }")…\"; }")

        chosen=$(rows | rofi "''${rofi_view[@]}" -dmenu -i -no-custom -format i -scroll-method 1 -p "$status") || exit 0
        [[ "$chosen" =~ ^[0-9]+$ ]] || exit 0

        case "''${actions[chosen]}" in
          connect)
            exec ${scripts.connect-galaxy-buds} connect
            ;;
          disconnect)
            exec ${scripts.connect-galaxy-buds} disconnect
            ;;
          battery-popup)
            "$gbc" app --show-battery-popup >/dev/null 2>&1 || true
            ;;
          codec)
            profiles=()
            profile_names=()
            while IFS=$'\t' read -r pname pdesc; do
              [ -z "$pname" ] && continue
              [ "$pname" = "off" ] && continue
              profiles+=("$pname")
              profile_names+=("$pdesc")
            done < <(printf '%s' "$pw_json" | jq -r --argjson id "$device_id" '
              [ .[] | select(.id == $id) ][0].info.params.EnumProfile // []
              | map(select(.available != "no"))
              | sort_by(-(.priority // 0))
              | .[]
              | "\(.name)\t\(.description)"
            ')

            # What is in parentheses goes below the name: "High Fidelity
            # Playback (A2DP Sink, codec AAC)"
            profile_rows() {
              local i text hint
              for i in "''${!profiles[@]}"; do
                text="''${profile_names[i]}"
                hint=""
                if [[ "$text" =~ ^(.+)\ \((.+)\)$ ]]; then
                  text="''${BASH_REMATCH[1]}"
                  hint="''${BASH_REMATCH[2]}"
                fi
                if [ "''${profiles[i]}" = "$cur_profile" ]; then
                  rofi_row chosen "$text" "Active''${hint:+ · $hint}" meta "$hint" active true
                else
                  rofi_row choice "$text" "$hint" meta "$hint"
                fi
              done
            }

            ${helpers.rofiView "buds-profile"}
            picked=$(profile_rows | rofi "''${rofi_view[@]}" -dmenu -i -no-custom -format i -scroll-method 1 -p "$dev_name") || exit 0
            [[ "$picked" =~ ^[0-9]+$ ]] || exit 0
            exec ${scripts.connect-galaxy-buds} profile "''${profiles[picked]}"
            ;;
          open)
            if [ "$gbc_running" = "true" ]; then
              "$gbc" app --activate-window >/dev/null 2>&1 || nohup "$gbc" >/dev/null 2>&1 &
            else
              nohup "$gbc" >/dev/null 2>&1 &
            fi
            ;;
          tray)
            if systemctl --user list-unit-files galaxy-buds-client.service 2>/dev/null | grep -q galaxy-buds-client; then
              systemctl --user start galaxy-buds-client.service
            else
              nohup "$gbc" /StartMinimized >/dev/null 2>&1 &
            fi
            notify low 3500 "GalaxyBudsClient started" "Running minimized in the system tray"
            ;;
          run\ *)
            act_id="''${actions[chosen]#run }"
            if ! output=$("$gbc" action --execute "$act_id" 2>&1); then
              notify normal 5000 "GalaxyBudsClient action failed" "''${output:-$act_id}" "$icon_panicked"
              exit 1
            fi
            ;;
        esac
      '';
  };
}
