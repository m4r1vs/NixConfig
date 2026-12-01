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

        preset=$(
          hyprctl monitors -j 2>/dev/null \
            | jq -r --arg desc "${monitorDesc}" '
                [.[] | select(.description == $desc and (.disabled | not))]
                | if length > 0 then (.[0].colorManagementPreset // "srgb") else empty end
              ' \
            || true
        )

        if [ -z "$preset" ]; then
          ${scripts.nixos-notify} -u low -e -h string:synchronous:toggle-hdr "HDR Display not connected"
          exit 0
        fi

        case "$preset" in
          hdr | hdredid)
            hyprctl eval 'hl.monitor({ ${monitorBase}, mode = "${sdrMode}", cm = "srgb" })' >/dev/null
            ${scripts.nixos-notify} -u low -e -h string:synchronous:toggle-hdr "HDR Disabled" "Switched LG 27GM950B-B to SDR"
            # Wait briefly for the monitor to exit HDR mode before syncing SDR brightness via DDC/CI
            (
              sleep 1.5
              ${scripts.sync-external-brightness}
            ) >/dev/null 2>&1 &
            ;;
          *)
            hyprctl eval 'hl.monitor({ ${monitorBase}, mode = "${hdrMode}", cm = "hdr" })' >/dev/null
            ${scripts.nixos-notify} -u low -e -h string:synchronous:toggle-hdr "HDR Enabled" "Switched LG 27GM950B-B to HDR (60Hz)"
            ;;
        esac
      '';
  };
}
