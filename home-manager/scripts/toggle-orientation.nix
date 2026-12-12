{
  pkgs,
  scripts,
  helpers,
  ...
}: let
  lg = helpers.lgUltragear;
  monitorDesc = lg.description;
  monitorBase = lg.luaFields;
  monitorBaseNoSdrMax = lg.luaFieldsWithoutSdrMax;
  monitorDualBase = lg.luaFieldsDualMode;
  monitorDualBaseNoSdrMax = lg.luaFieldsDualModeWithoutSdrMax;
  sdrMode = lg.modes.sdr;
  hdrMode = lg.modes.hdr;
  dualModeFallback = lg.dualMode.mode;
in {
  toggle-orientation = helpers.mkScript {
    name = "toggle-orientation";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.hyprland
      pkgs.jq
    ];
    text =
      # bash
      ''
        ${helpers.hyprEnv}
        ensure_hypr_env

        monitor_info=$(
          hyprctl monitors -j 2>/dev/null \
            | jq -r --arg desc "${monitorDesc}" '
                [.[] | select(.description == $desc and (.disabled | not))]
                | if length > 0 then
                    .[0]
                    | ${lg.jqDualModeVars}
                    | "\(.transform // 0)\t\(.colorManagementPreset // "srgb")\t\(.sdrMaxLuminance // 380)\t\($is_dual_mode)\t\($dual_mode)"
                  else empty end
              ' \
            || true
        )

        if [ -z "$monitor_info" ]; then
          ${scripts.nixos-notify} -u low -i ${../../assets/nix-flake/with-monitor.png} -e -h string:synchronous:toggle-orientation "External Display not connected"
          exit 0
        fi

        IFS=$'\t' read -r transform preset sdr_max is_dual_mode dual_mode <<< "$monitor_info"

        if [ "$is_dual_mode" = "1" ]; then
          active_base='${monitorDualBase}'
          active_base_no_sdr_max='${monitorDualBaseNoSdrMax}'
          active_sdr_mode="$dual_mode"
          [ "$active_sdr_mode" != "-" ] || active_sdr_mode="${dualModeFallback}"
          active_hdr_mode="$active_sdr_mode"
        else
          active_base='${monitorBase}'
          active_base_no_sdr_max='${monitorBaseNoSdrMax}'
          active_sdr_mode="${sdrMode}"
          active_hdr_mode="${hdrMode}"
        fi

        case "$preset" in
          hdr | hdredid)
            mode="$active_hdr_mode"
            cm="$preset"
            ;;
          dp3 | dcip3)
            mode="$active_sdr_mode"
            cm="dp3"
            ;;
          *)
            mode="$active_sdr_mode"
            cm="srgb"
            ;;
        esac

        case "$transform" in
          0)
            next_transform=1
            title="Portrait Mode"
            body="Switched LG 27GM950B-B to portrait orientation"
            ;;
          *)
            next_transform=0
            title="Horizontal Mode"
            body="Switched LG 27GM950B-B to horizontal orientation"
            ;;
        esac

        case "$cm" in
          hdr | hdredid)
            lua_cmd=$(printf 'hl.monitor({ %s, mode = "%s", cm = "%s", transform = %d, sdr_max_luminance = %d })' \
              "$active_base_no_sdr_max" "$mode" "$cm" "$next_transform" "$sdr_max")
            ;;
          *)
            lua_cmd=$(printf 'hl.monitor({ %s, mode = "%s", cm = "%s", transform = %d })' \
              "$active_base" "$mode" "$cm" "$next_transform")
            ;;
        esac
        hyprctl eval "$lua_cmd" >/dev/null
        ${scripts.nixos-notify} -u low -i ${../../assets/nix-flake/with-monitor.png} -e -h string:synchronous:toggle-orientation "$title" "$body"
      '';
  };
}
