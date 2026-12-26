{
  pkgs,
  host,
  scripts,
  helpers,
  ...
}: let
  text = macOS: linux:
    if host.isDarwin
    then macOS
    else linux;
in {
  rofi-lights = helpers.mkScript {
    name = "rofi-lights";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.gawk
      pkgs.gnugrep
      pkgs.gnused
      pkgs.jq
      pkgs.openhue-cli
    ];
    text =
      # bash
      ''
        icon="nix-mascot-with-lantern"
        state_file="''${XDG_RUNTIME_DIR:-/tmp}/rofi-lights-state.json"

        notify() {
          local urgency="$1"
          local summary="$2"
          local body="$3"
          ${scripts.nixos-notify} -u "$urgency" -e -t 4000 -n "$icon" -h string:synchronous:manage-lights "$summary" "$body"
        }

        ${helpers.rofiPlaceholder}
        ${helpers.rofiRows}
        ${
          if host.isDarwin
          then ''
            # header VIEW PLACEHOLDER MESSAGE STATUS [SELECTION]: one look for
            # all menus
            header() {
              set_placeholder "$2"
              set_message "$3"
            }

            # room_row ICON NAME BRIGHTNESS SCENE INFO
            room_row() {
              rofi_row "$1" "$2" "$3''${4:+ · $4}" info "$5"
            }
            lit=()
            quiet=()
          ''
          else ''
            # header VIEW PLACEHOLDER MESSAGE STATUS [SELECTION]: the view has its
            # own placeholder, and STATUS is for the search field. SELECTION is
            # the index of a row, or nothing to stay where it is
            header() {
              case "$1" in
                rooms) ${helpers.rofiLayout "lights"} ;;
                room) ${helpers.rofiLayout "lights-room"} ;;
                unreachable) ${helpers.rofiLayout "lights-unreachable"} ;;
                setup) ${helpers.rofiLayout "lights-setup"} ;;
              esac
              printf '\000prompt\037%s\n' "$4"
              printf '\000markup-rows\037%s\n' "$([ "$1" = rooms ] && echo true || echo false)"
              # rofi reads keep-selection before the next choice, but
              # new-selection after this one
              printf '\000keep-selection\037true\n'
              [ -z "''${5-0}" ] || printf '\000new-selection\037%s\n' "''${5-0}"
            }

            # room_row ICON NAME BRIGHTNESS SCENE INFO [OPTION VALUE]…
            room_row() {
              local text
              text=$(pango_escape "$2")
              [ -z "$4" ] || text+="&#10;<span size='12pt' weight='normal'>$(pango_escape "$4")</span>"
              rofi_row "$1" "$text" "$3" info "$5" "''${@:6}"
            }
            # Options of what is on, and of what is not a room, scene or light
            lit=(active true)
            quiet=(urgent true)
          ''
        }
        ${helpers.hueBridge {maxTime = 4;}}
        cfg_file=$(find_config)
        bridge=""
        api_key=""
        if [ -n "$cfg_file" ]; then
          bridge=$(read_cfg_key "$cfg_file" "bridge")
          api_key=$(read_cfg_key "$cfg_file" "key")
        fi

        fetch_state() {
          local tmp_dir rooms_out smart_out lights_out pid_rooms pid_smart pid_lights rc_rooms
          tmp_dir=$(mktemp -d)
          rooms_out="$tmp_dir/rooms.json"
          smart_out="$tmp_dir/smart.json"
          lights_out="$tmp_dir/lights.json"

          timeout 5 openhue get rooms --json >"$rooms_out" 2>/dev/null &
          pid_rooms=$!

          pid_smart=""
          pid_lights=""
          if [ -n "$bridge" ] && [ -n "$api_key" ]; then
            bridge_get "smart_scene" >"$smart_out" &
            pid_smart=$!
            bridge_get "light" >"$lights_out" &
            pid_lights=$!
          fi

          rc_rooms=0
          wait "$pid_rooms" || rc_rooms=$?
          [ -z "$pid_smart" ] || wait "$pid_smart" || true
          [ -z "$pid_lights" ] || wait "$pid_lights" || true

          if [ "$rc_rooms" -ne 0 ] || [ ! -s "$rooms_out" ] || ! jq -e 'type == "array" or type == "object"' "$rooms_out" >/dev/null 2>&1; then
            rm -rf "$tmp_dir"
            return 1
          fi

          # Neither is essential
          local out
          for out in "$smart_out" "$lights_out"; do
            if ! jq -e 'type == "object" and (.data | type == "array")' "$out" >/dev/null 2>&1; then
              printf '{"data":[]}\n' >"$out"
            fi
          done

          jq -n \
            --slurpfile rooms_raw "$rooms_out" \
            --slurpfile smart_raw "$smart_out" \
            --slurpfile lights_raw "$lights_out" '
            ($rooms_raw[0] | if type == "array" then . elif type == "object" then [.] else [] end) as $rooms |
            ($smart_raw[0].data // []) as $smart |
            ($lights_raw[0].data // []) as $lights |
            {
              rooms: (
                $rooms
                | map(
                    . as $r |
                    {
                      id: (.Id // ""),
                      name: (.Name // "Unnamed Room"),
                      grouped_light_id: (.GroupedLight.Id // ""),
                      on: ((.GroupedLight.HueData.on.on // false) == true),
                      brightness: ((.GroupedLight.HueData.dimming.brightness // 0) | round),
                      # A room contains devices, and a device has lights
                      lights: (
                        [$r.HueData.children[]?.rid, $r.Devices[]?.Id] as $devices
                        | $lights
                        | map(select(.owner.rid as $owner | $devices | index([$owner])))
                        | map({
                            id: .id,
                            name: (.metadata.name // "Light"),
                            on: (.on.on == true),
                            brightness: (.dimming.brightness | if . == null then null else round end)
                          })
                        | sort_by(.name | ascii_downcase)
                      ),
                      smart_scenes: (
                        $smart
                        | map(select((.group.rid // "") == ($r.Id // "")))
                        | map({
                            id: (.id // ""),
                            name: (.metadata.name // "All-day scene"),
                            active: (
                              (.state | if type == "string" then . elif type == "object" then (.status // "") else "" end)
                              == "active"
                            )
                          })
                        | sort_by(.name | ascii_downcase)
                      ),
                      scenes: (
                        (.Scenes // [])
                        | map({
                            id: (.Id // ""),
                            name: (.Name // "Unnamed Scene"),
                            active: (((.HueData.status.active // "inactive") != "inactive") and ((.HueData.status.active // "") != ""))
                          })
                        | sort_by(.name | ascii_downcase)
                      )
                    }
                  )
                | sort_by(.name | ascii_downcase)
              )
            }
          ' >"''${state_file}.tmp" && mv "''${state_file}.tmp" "$state_file"

          rm -rf "$tmp_dir"
          return 0
        }

        render_setup_menu() {
          printf '\000data\037setup\n'
          printf '\000no-custom\037true\n'
          header setup "Hue setup..." "Hue Bridge not configured • Press Enter to pair" ""
          rofi_row settings "Pair Philips Hue Bridge" "${text "openhue setup" ""}" info setup
        }

        render_unreachable_menu() {
          printf '\000data\037error\n'
          printf '\000no-custom\037true\n'
          header unreachable "Hue Bridge..." "Hue Bridge unreachable''${bridge:+ ($bridge)}" ""
          rofi_row refresh "${text "Retry connecting to Hue Bridge" "Try again"}" "" info retry
          rofi_row settings "${text "Re-run openhue setup" "Set up the bridge"}" "" info setup
        }

        render_rooms_menu() {
          printf '\000data\037rooms\n'
          printf '\000no-custom\037true\n'
          printf '\000keep-selection\037false\n'

          local total_rooms on_rooms message status
          total_rooms=$(jq -r '.rooms | length' "$state_file" 2>/dev/null || printf '0')
          on_rooms=$(jq -r '[.rooms[] | select(.on)] | length' "$state_file" 2>/dev/null || printf '0')
          if [ "$total_rooms" -eq 0 ]; then
            message="No Hue rooms found"
            status="No rooms"
          elif [ "$on_rooms" -eq 0 ]; then
            message="All lights off (''${total_rooms} rooms)"
            status="All off"
          else
            message="''${on_rooms} of ''${total_rooms} rooms on"
            status="''${on_rooms} of ''${total_rooms} on"
          fi
          header rooms "Select a room..." "$message" "$status" ${text "" ''"$(jq -r --arg id "''${1:-}" '[.rooms[].id] | index($id) // 0' "$state_file" 2>/dev/null || printf 0)"''}

          local any_on="false"
          local id name is_on bri active_scene
          while IFS=$'\t' read -r id name is_on bri active_scene; do
            [ -z "$id" ] && continue
            if [ "$is_on" = "true" ]; then
              any_on="true"
              room_row light-on "$name" "''${bri}%" "$active_scene" "room:$id" "''${lit[@]}"
            else
              room_row light-off "$name" "Off" "" "room:$id"
            fi
          done < <(jq -r '
            .rooms[]
            | [
                .id,
                .name,
                (.on | tostring),
                (.brightness | tostring),
                (
                  ([.smart_scenes[] | select(.active) | .name][0])
                  // ([.scenes[] | select(.active) | .name][0])
                  // ""
                )
              ]
            | @tsv
          ' "$state_file")

          if [ "$any_on" = "true" ]; then
            ${text
          ''rofi_row light-off "All Lights Off" "" info all-off''
          ''room_row light-off "Every room" "All off" "" all-off meta "all lights off" "''${quiet[@]}"''}
          fi
        }

        render_room_menu() {
          local room_id="$1"
          local keep_sel="''${2:-false}"

          local room_json
          room_json=$(jq -c --arg id "$room_id" '.rooms[] | select(.id == $id)' "$state_file")
          if [ -z "$room_json" ]; then
            render_rooms_menu
            return
          fi

          local name is_on bri active_scene default_smart
          name=$(printf '%s' "$room_json" | jq -r '.name')
          is_on=$(printf '%s' "$room_json" | jq -r '.on | tostring')
          bri=$(printf '%s' "$room_json" | jq -r '.brightness | tostring')
          active_scene=$(printf '%s' "$room_json" | jq -r '
            ([.smart_scenes[] | select(.active) | .name][0])
            // ([.scenes[] | select(.active) | .name][0])
            // ""
          ')
          default_smart=$(printf '%s' "$room_json" | jq -r '.smart_scenes[0].name // ""')

          printf '\000data\037room:%s\n' "$room_id"
          printf '\000no-custom\037false\n'
          printf '\000keep-selection\037%s\n' "$keep_sel"

          local placeholder="Select action or type brightness %..." selection=0
          [ "$keep_sel" = "false" ] || selection=""
          if [ "$is_on" = "true" ]; then
            header room "$placeholder" "''${name} • ''${bri}%''${active_scene:+ • $active_scene}" "''${name} · ''${bri}%" "$selection"
            rofi_row light-off "Turn lights off" "" info "off:$room_id" "''${quiet[@]}"
          else
            header room "$placeholder" "''${name} • Off" "''${name} · Off" "$selection"
            rofi_row light-on "Turn lights on" "$default_smart" info "on:$room_id" "''${quiet[@]}"
          fi

          # Brightness +/- 10% (keeps Rofi open)
          local next_up next_down up_hint down_hint
          if [ "$is_on" = "true" ]; then
            next_up=$((bri + 10))
            [ "$next_up" -gt 100 ] && next_up=100
            next_down=$((bri - 10))
            [ "$next_down" -lt 1 ] && next_down=1

            if [ "$bri" -ge 100 ]; then
              up_hint="100% max"
            else
              up_hint="''${bri}% → ''${next_up}%"
            fi
            if [ "$bri" -le 1 ]; then
              down_hint="1% min"
            else
              down_hint="''${bri}% → ''${next_down}%"
            fi
          else
            up_hint="Off → 10%"
            down_hint="Off → 1%"
          fi

          rofi_row brighter "Brightness +10%" "$up_hint" info "bri:$room_id:+10" "''${quiet[@]}"
          rofi_row darker "Brightness −10%" "$down_hint" info "bri:$room_id:-10" "''${quiet[@]}"

          # All-day smart scenes
          local sid sname sactive
          while IFS=$'\t' read -r sid sname sactive; do
            [ -z "$sid" ] && continue
            if [ "$sactive" = "true" ] && [ "$is_on" = "true" ]; then
              rofi_row all-day "$sname" "All-day · Active" info "smart:$room_id:$sid" "''${lit[@]}"
            else
              rofi_row all-day "$sname" "All-day" info "smart:$room_id:$sid"
            fi
          done < <(printf '%s' "$room_json" | jq -r '.smart_scenes[] | [.id, .name, (.active | tostring)] | @tsv')

          # Defined Hue scenes for this room
          while IFS=$'\t' read -r sid sname sactive; do
            [ -z "$sid" ] && continue
            if [ "$sactive" = "true" ] && [ "$is_on" = "true" ]; then
              rofi_row scene "$sname" "Active" info "scene:$room_id:$sid" "''${lit[@]}"
            else
              rofi_row scene "$sname" "" info "scene:$room_id:$sid"
            fi
          done < <(printf '%s' "$room_json" | jq -r '.scenes[] | [.id, .name, (.active | tostring)] | @tsv')

          # Every light by itself. Choosing one switches it and keeps the menu open
          local lid lname lon lbri
          while IFS=$'\t' read -r lid lname lon lbri; do
            [ -z "$lid" ] && continue
            if [ "$lon" = "true" ]; then
              rofi_row light-on "$lname" "''${lbri:-On}" info "light:$room_id:$lid" "''${lit[@]}"
            else
              rofi_row light-off "$lname" "Off" info "light:$room_id:$lid"
            fi
          done < <(printf '%s' "$room_json" | jq -r '
            .lights[] | [.id, .name, (.on | tostring), (if .brightness then "\(.brightness)%" else "" end)] | @tsv
          ')

          rofi_row back "Back" "" info back "''${quiet[@]}"
        }

        turn_room_off() {
          local room_id="$1"
          local gl_id
          gl_id=$(jq -r --arg id "$room_id" '.rooms[] | select(.id == $id) | .grouped_light_id // ""' "$state_file")
          if [ -n "$gl_id" ] && bridge_put "grouped_light/''${gl_id}" '{"on":{"on":false}}'; then
            return 0
          fi
          timeout 5 openhue set room "$room_id" --off >/dev/null 2>&1
        }

        turn_room_on() {
          local room_id="$1"
          local smart_id gl_id
          smart_id=$(jq -r --arg id "$room_id" '.rooms[] | select(.id == $id) | .smart_scenes[0].id // ""' "$state_file")
          if [ -n "$smart_id" ] && bridge_put "smart_scene/''${smart_id}" '{"recall":{"action":"activate"}}'; then
            return 0
          fi
          gl_id=$(jq -r --arg id "$room_id" '.rooms[] | select(.id == $id) | .grouped_light_id // ""' "$state_file")
          if [ -n "$gl_id" ] && bridge_put "grouped_light/''${gl_id}" '{"on":{"on":true}}'; then
            return 0
          fi
          timeout 5 openhue set room "$room_id" --on >/dev/null 2>&1
        }

        set_room_brightness() {
          local room_id="$1"
          local target_bri="$2"
          local gl_id
          gl_id=$(jq -r --arg id "$room_id" '.rooms[] | select(.id == $id) | .grouped_light_id // ""' "$state_file")

          local ok=false
          if [ -n "$gl_id" ] && bridge_put "grouped_light/''${gl_id}" "{\"on\":{\"on\":true},\"dimming\":{\"brightness\":''${target_bri}}}"; then
            ok=true
          elif timeout 5 openhue set room "$room_id" --on --brightness "$target_bri" >/dev/null 2>&1; then
            ok=true
          fi

          if [ "$ok" = "true" ]; then
            jq --arg id "$room_id" --argjson bri "$target_bri" '
              .rooms |= map(
                if .id == $id then
                  .on = true
                  | .brightness = $bri
                  | .lights |= map(.on = true | if .brightness then .brightness = $bri else . end)
                else . end
              )
            ' "$state_file" >"''${state_file}.tmp" && mv "''${state_file}.tmp" "$state_file"
            return 0
          fi
          return 1
        }

        # Switches a light, and the state file with it. The room is on while one of
        # its lights is
        toggle_light() {
          local room_id="$1" light_id="$2" on
          on=$(jq -r --arg id "$light_id" 'first(.rooms[].lights[] | select(.id == $id) | .on | not)' "$state_file")
          [ -n "$on" ] || return 1
          bridge_put "light/''${light_id}" "{\"on\":{\"on\":''${on}}}" || return 1
          jq --arg room "$room_id" --arg id "$light_id" --argjson on "$on" '
            .rooms |= map(
              if .id == $room then
                (.lights |= map(if .id == $id then .on = $on else . end))
                | .on = any(.lights[]; .on)
              else . end
            )
          ' "$state_file" >"''${state_file}.tmp" && mv "''${state_file}.tmp" "$state_file"
        }

        activate_smart_scene() {
          local smart_id="$1"
          bridge_put "smart_scene/''${smart_id}" '{"recall":{"action":"activate"}}'
        }

        activate_scene() {
          local scene_id="$1"
          if bridge_put "scene/''${scene_id}" '{"recall":{"action":"active"}}'; then
            return 0
          fi
          timeout 5 openhue set scene "$scene_id" >/dev/null 2>&1
        }

        retv="''${ROFI_RETV:-0}"
        info="''${ROFI_INFO:-}"
        data="''${ROFI_DATA:-}"

        # Initial invocation
        if [ "$retv" -eq 0 ]; then
          if [ -z "$cfg_file" ]; then
            render_setup_menu
            exit 0
          fi
          if ! fetch_state; then
            notify normal "Manage Lights" "Could not reach Hue Bridge''${bridge:+ at $bridge}"
            render_unreachable_menu
            exit 0
          fi
          render_rooms_menu
          exit 0
        fi

        # Custom input (e.g. typing "45%" inside a room submenu)
        if [ "$retv" -eq 2 ]; then
          if [[ "$data" == room:* ]] && [ -f "$state_file" ]; then
            room_id="''${data#room:}"
            typed="''${1:-}"
            if [[ "$typed" =~ ^[[:space:]]*([0-9]+)%?[[:space:]]*$ ]]; then
              val=$((10#''${BASH_REMATCH[1]}))
              if [ "$val" -eq 0 ]; then
                turn_room_off "$room_id" || notify normal "Manage Lights" "Failed to turn room off"
                exit 0
              fi
              [ "$val" -gt 100 ] && val=100
              if ! set_room_brightness "$room_id" "$val"; then
                notify normal "Manage Lights" "Failed to set brightness to ''${val}%"
              fi
              render_room_menu "$room_id" "false"
              exit 0
            fi
            render_room_menu "$room_id" "false"
            exit 0
          fi
          exit 0
        fi

        # Standard selection (ROFI_RETV == 1)
        case "$info" in
          setup)
            ${
          if host.isDarwin
          then ''nohup "${pkgs.ghostty}/bin/ghostty" --wait-after-command=true -e "${pkgs.openhue-cli}/bin/openhue" setup </dev/null >/dev/null 2>&1 &''
          else ''nohup "${pkgs.ghostty}/bin/ghostty" --class=ghostty.openhue --wait-after-command=true -e "${pkgs.openhue-cli}/bin/openhue" setup </dev/null >/dev/null 2>&1 &''
        }
            exit 0
            ;;
          retry)
            if ! fetch_state; then
              notify normal "Manage Lights" "Still unable to reach Hue Bridge''${bridge:+ at $bridge}"
              render_unreachable_menu
              exit 0
            fi
            render_rooms_menu
            ;;
          back)
            if [ -f "$state_file" ]; then
              render_rooms_menu "''${data#room:}"
            fi
            ;;
          room:*)
            room_id="''${info#room:}"
            render_room_menu "$room_id" "false"
            ;;
          all-off)
            if [ -f "$state_file" ]; then
              while IFS= read -r rid; do
                [ -z "$rid" ] && continue
                turn_room_off "$rid" || true
              done < <(jq -r '.rooms[] | select(.on) | .id' "$state_file")
            fi
            exit 0
            ;;
          off:*)
            room_id="''${info#off:}"
            turn_room_off "$room_id" || notify normal "Manage Lights" "Failed to turn room off"
            exit 0
            ;;
          on:*)
            room_id="''${info#on:}"
            turn_room_on "$room_id" || notify normal "Manage Lights" "Failed to turn room on"
            exit 0
            ;;
          bri:*)
            rest="''${info#bri:}"
            room_id="''${rest%:*}"
            delta="''${rest##*:}"
            if [ -f "$state_file" ]; then
              is_on=$(jq -r --arg id "$room_id" '.rooms[] | select(.id == $id) | .on | tostring' "$state_file")
              cur_bri=$(jq -r --arg id "$room_id" '.rooms[] | select(.id == $id) | .brightness' "$state_file")
              if [ "$is_on" != "true" ]; then
                if [ "$delta" = "+10" ]; then
                  new_bri=10
                else
                  new_bri=1
                fi
              else
                new_bri=$((cur_bri + delta))
                [ "$new_bri" -gt 100 ] && new_bri=100
                [ "$new_bri" -lt 1 ] && new_bri=1
              fi
              if ! set_room_brightness "$room_id" "$new_bri"; then
                notify normal "Manage Lights" "Failed to adjust brightness"
              fi
              render_room_menu "$room_id" "true"
            fi
            ;;
          light:*)
            rest="''${info#light:}"
            room_id="''${rest%%:*}"
            toggle_light "$room_id" "''${rest#*:}" || notify normal "Manage Lights" "Failed to switch the light"
            render_room_menu "$room_id" "true"
            ;;
          smart:*)
            rest="''${info#smart:}"
            smart_id="''${rest#*:}"
            activate_smart_scene "$smart_id" || notify normal "Manage Lights" "Failed to activate all-day scene"
            exit 0
            ;;
          scene:*)
            rest="''${info#scene:}"
            scene_id="''${rest#*:}"
            activate_scene "$scene_id" || notify normal "Manage Lights" "Failed to activate scene"
            exit 0
            ;;
        esac
      '';
  };
}
