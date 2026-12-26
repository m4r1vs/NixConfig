{
  pkgs,
  scripts,
  helpers,
  ...
}: {
  rofi-nightlight = helpers.mkScript {
    name = "rofi-nightlight";
    runtimeInputs = [
      pkgs.rofi
    ];
    text =
      # bash
      ''
        ${helpers.rofiRows}

        read -r mode cur_t cur_g s_temp _ s_elev s_phase <<<"$(${scripts.nightlight} status)"

        # icon|text|value|what nightlight gets
        entries=(
          "all-day|Auto|''${s_temp}K|auto"
          "light-off|Off|6500K|off"
          "dusk|Mild|5000K|set 5000"
          "evening|Warm|4200K|set 4200"
          "night|Night|3800K|set 3800"
          "candle|Candle|2800K|set 2800"
          "brighter|Warmer|−300K|step -300"
          "darker|Cooler|+300K|step 300"
          "dim|Dim|85%|gamma 85"
          "brighter|Full|100%|gamma 100"
        )

        # Green is the current preset
        current=""
        case "$mode" in
          auto | off) current="$mode" ;;
          manual) current="set $cur_t" ;;
        esac

        rows() {
          local entry icon text value action
          for entry in "''${entries[@]}"; do
            IFS='|' read -r icon text value action <<<"$entry"
            case "$action" in
              "$current") rofi_row "$icon" "$text" "$value" active true ;;
              step* | gamma*) rofi_row "$icon" "$text" "$value" urgent true ;;
              *) rofi_row "$icon" "$text" "$value" ;;
            esac
          done
        }

        case "$mode" in
          auto)   status="Auto · ''${cur_t}K · ''${s_phase}, Sun ''${s_elev/-/−}°" ;;
          off)    status="Off · 6500K" ;;
          manual) status="Manual · ''${cur_t}K · ''${cur_g}%" ;;
          *)      status="''${cur_t}K" ;;
        esac

        ${helpers.rofiView "nightlight"}
        # The index and the text, as anything can be typed as well
        chosen=$(rows | rofi "''${rofi_view[@]}" -dmenu -i -format 'i f' -p "$status") || exit 0
        index="''${chosen%% *}"
        typed="''${chosen#* }"

        if [[ "$index" =~ ^[0-9]+$ ]]; then
          read -r -a action <<<"''${entries[index]##*|}"
          ${scripts.nightlight} "''${action[@]}"
        # An arbitrary Kelvin (e.g. "3400" or "3400K") or gamma ("80%")
        elif [[ "$typed" =~ ^[[:space:]]*([0-9]+)%[[:space:]]*$ ]]; then
          ${scripts.nightlight} gamma "''${BASH_REMATCH[1]}"
        elif [[ "$typed" =~ ^[[:space:]]*([0-9]+)[Kk]?[[:space:]]*$ ]]; then
          ${scripts.nightlight} set "''${BASH_REMATCH[1]}"
        fi
      '';
  };
}
