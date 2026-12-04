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
  sdrMode = lg.modes.sdr;
  hdrMode = lg.modes.hdr;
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
                | if length > 0 then "\(.[0].transform // 0)\t\(.[0].colorManagementPreset // "srgb")\t\(.[0].sdrMaxLuminance // 380)" else empty end
              ' \
            || true
        )

        if [ -z "$monitor_info" ]; then
          ${scripts.nixos-notify} -u low -e -h string:synchronous:toggle-orientation "External Display not connected"
          exit 0
        fi

        IFS=$'\t' read -r transform preset sdr_max <<< "$monitor_info"

        case "$preset" in
          hdr | hdredid)
            mode="${hdrMode}"
            cm="$preset"
            ;;
          dp3 | dcip3)
            mode="${sdrMode}"
            cm="dp3"
            ;;
          *)
            mode="${sdrMode}"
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
              '${monitorBaseNoSdrMax}' "$mode" "$cm" "$next_transform" "$sdr_max")
            ;;
          *)
            lua_cmd=$(printf 'hl.monitor({ %s, mode = "%s", cm = "%s", transform = %d })' \
              '${monitorBase}' "$mode" "$cm" "$next_transform")
            ;;
        esac
        hyprctl eval "$lua_cmd" >/dev/null
        ${scripts.nixos-notify} -u low -e -h string:synchronous:toggle-orientation "$title" "$body"
      '';
  };
}
