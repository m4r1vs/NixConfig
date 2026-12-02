{
  pkgs,
  scripts,
  helpers,
  ...
}: let
  monitorDesc = "LG Electronics LG ULTRAGEAR+ 605NTLEM5160";
  monitorBase = ''output = "desc:${monitorDesc}", position = "auto-up", scale = 2, bitdepth = 10, vrr = 1, sdrbrightness = 1.2, sdr_min_luminance = 0.005, sdr_max_luminance = 300'';
  sdrMode = "5120x2880@144.05";
  hdrMode = "5120x2880@60.02";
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
        if [ -z "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ]; then
          sig=$(hyprctl instances -j 2>/dev/null | jq -r '.[0].instance // empty' || true)
          if [ -n "$sig" ]; then
            export HYPRLAND_INSTANCE_SIGNATURE="$sig"
          fi
        fi

        monitor_info=$(
          hyprctl monitors -j 2>/dev/null \
            | jq -r --arg desc "${monitorDesc}" '
                [.[] | select(.description == $desc and (.disabled | not))]
                | if length > 0 then "\(.[0].transform // 0)\t\(.[0].colorManagementPreset // "srgb")" else empty end
              ' \
            || true
        )

        if [ -z "$monitor_info" ]; then
          ${scripts.nixos-notify} -u low -e -h string:synchronous:toggle-orientation "External Display not connected"
          exit 0
        fi

        IFS=$'\t' read -r transform preset <<< "$monitor_info"

        case "$preset" in
          hdr | hdredid)
            mode="${hdrMode}"
            cm="hdr"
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

        lua_cmd=$(printf 'hl.monitor({ %s, mode = "%s", cm = "%s", transform = %d })' \
          '${monitorBase}' "$mode" "$cm" "$next_transform")
        hyprctl eval "$lua_cmd" >/dev/null
        ${scripts.nixos-notify} -u low -e -h string:synchronous:toggle-orientation "$title" "$body"
      '';
  };
}
