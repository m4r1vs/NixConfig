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
  toggle-hdr = helpers.mkScript {
    name = "toggle-hdr";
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
                | if length > 0 then "\(.[0].colorManagementPreset // "srgb")\t\(.[0].transform // 0)" else empty end
              ' \
            || true
        )

        if [ -z "$monitor_info" ]; then
          ${scripts.nixos-notify} -u low -e -h string:synchronous:toggle-hdr "HDR Display not connected"
          exit 0
        fi

        IFS=$'\t' read -r preset transform <<< "$monitor_info"

        case "$preset" in
          hdr | hdredid)
            lua_cmd=$(printf 'hl.monitor({ %s, mode = "%s", cm = "srgb", transform = %d })' \
              '${monitorBase}' "${sdrMode}" "$transform")
            hyprctl eval "$lua_cmd" >/dev/null
            ${scripts.nixos-notify} -u low -e -h string:synchronous:toggle-hdr "HDR Disabled" "Switched LG 27GM950B-B to SDR"
            # Wait briefly for the monitor to exit HDR mode before syncing SDR brightness via DDC/CI
            (
              sleep 1.5
              ${scripts.sync-external-brightness}
            ) >/dev/null 2>&1 &
            ;;
          *)
            lua_cmd=$(printf 'hl.monitor({ %s, mode = "%s", cm = "hdr", transform = %d })' \
              '${monitorBase}' "${hdrMode}" "$transform")
            hyprctl eval "$lua_cmd" >/dev/null
            ${scripts.nixos-notify} -u low -e -h string:synchronous:toggle-hdr "HDR Enabled" "Switched LG 27GM950B-B to HDR (60Hz)"
            ;;
        esac
      '';
  };
}
