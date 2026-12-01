{
  pkgs,
  scripts,
  helpers,
  ...
}: let
  monitorDesc = "LG Electronics LG ULTRAGEAR+ 605NTLEM5160";
  monitorBase = ''output = "desc:${monitorDesc}", mode = "5120x2880@144.05", position = "auto-up", scale = 2, bitdepth = 10, vrr = 1, sdrbrightness = 1.2, sdr_min_luminance = 0.005, sdr_max_luminance = 300'';
in {
  toggle-p3 = helpers.mkScript {
    name = "toggle-p3";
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

        preset=$(
          hyprctl monitors -j 2>/dev/null \
            | jq -r --arg desc "${monitorDesc}" '
                [.[] | select(.description == $desc and (.disabled | not))]
                | if length > 0 then (.[0].colorManagementPreset // "srgb") else empty end
              ' \
            || true
        )

        if [ -z "$preset" ]; then
          ${scripts.nixos-notify} -u low -e -h string:synchronous:toggle-p3 "P3 Display not connected"
          exit 0
        fi

        case "$preset" in
          dp3 | dcip3)
            hyprctl eval 'hl.monitor({ ${monitorBase}, cm = "srgb" })' >/dev/null
            ${scripts.nixos-notify} -u low -e -h string:synchronous:toggle-p3 "SDR sRGB Enabled" "Switched LG 27GM950B-B to SDR sRGB"
            ;;
          hdr | hdredid)
            hyprctl eval 'hl.monitor({ ${monitorBase}, cm = "dp3" })' >/dev/null
            ${scripts.nixos-notify} -u low -e -h string:synchronous:toggle-p3 "SDR P3 Enabled" "Switched LG 27GM950B-B to SDR Display P3"
            # Wait briefly for the monitor to exit HDR mode before syncing SDR brightness via DDC/CI
            (
              sleep 1.5
              ${scripts.sync-external-brightness}
            ) >/dev/null 2>&1 &
            ;;
          *)
            hyprctl eval 'hl.monitor({ ${monitorBase}, cm = "dp3" })' >/dev/null
            ${scripts.nixos-notify} -u low -e -h string:synchronous:toggle-p3 "SDR P3 Enabled" "Switched LG 27GM950B-B to SDR Display P3"
            ;;
        esac
      '';
  };
}
