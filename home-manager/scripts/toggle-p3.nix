{
  pkgs,
  lib,
  config,
  systemArgs,
  scripts,
  helpers,
  ...
}: let
  lg = helpers.lgUltragear;
  monitorDesc = lg.description;
  monitorBase = ''${lg.luaFields}, mode = "${lg.modes.sdr}"'';
  hmCfg = config.home-manager.users.${systemArgs.username} or {};
  hasHyprsunset = hmCfg.services.configured.hyprsunset.enable or false;
  # LG 27GM950B-B OSD Game Mode (VCP 0x15):
  #   0x0f = sRGB, 0x19 = DCI-P3
  osdModeSrgb = "0x0f";
  osdModeP3 = "0x19";
in {
  toggle-p3 = helpers.mkScript {
    name = "toggle-p3";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.ddcutil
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
                | if length > 0 then "\(.[0].name)\t\(.[0].colorManagementPreset // "srgb")\t\(.[0].transform // 0)" else empty end
              ' \
            || true
        )

        if [ -z "$monitor_info" ]; then
          ${scripts.nixos-notify} -u low -e -h string:synchronous:toggle-p3 "P3 Display not connected"
          exit 0
        fi

        IFS=$'\t' read -r connector preset transform <<< "$monitor_info"

        find_i2c_bus() {
          for candidate in /sys/class/drm/card*-"''${connector}"/i2c-* /sys/class/drm/card*-"''${connector}"/ddc; do
            [ -e "$candidate" ] || continue
            i2c_dev=$(basename "$(readlink -f "$candidate")")
            candidate_bus="''${i2c_dev#i2c-}"
            if [[ "$candidate_bus" =~ ^[0-9]+$ ]] && [ -w "/dev/i2c-$candidate_bus" ]; then
              printf '%s\n' "$candidate_bus"
              return 0
            fi
          done
          return 1
        }

        set_osd_mode() {
          local mode="$1"
          local bus
          bus=$(find_i2c_bus || true)
          if [ -n "$bus" ]; then
            ddcutil --bus "$bus" --permit-unknown-feature --noverify --sleep-multiplier .4 setvcp 15 "$mode" >/dev/null 2>&1 || true
          fi
        }

        case "$preset" in
          dp3 | dcip3)
            lua_cmd=$(printf 'hl.monitor({ %s, cm = "srgb", transform = %d })' \
              '${monitorBase}' "$transform")
            hyprctl eval "$lua_cmd" >/dev/null
            set_osd_mode "${osdModeSrgb}"
            ${scripts.nixos-notify} -u low -e -h string:synchronous:toggle-p3 "SDR sRGB Enabled" "Switched LG 27GM950B-B to SDR sRGB"
            (
              sleep 0.5
              ${scripts.sync-external-brightness} --force
            ) >/dev/null 2>&1 &
            ;;
          hdr | hdredid)
            lua_cmd=$(printf 'hl.config({ render = { use_fp16 = 0 } }); hl.monitor({ %s, cm = "dp3", transform = %d })' \
              '${monitorBase}' "$transform")
            hyprctl eval "$lua_cmd" >/dev/null
            ${lib.optionalString hasHyprsunset "${scripts.nightlight} sync >/dev/null 2>&1 || true"}
            ${scripts.nixos-notify} -u low -e -h string:synchronous:toggle-p3 "SDR P3 Enabled" "Switched LG 27GM950B-B to SDR Display P3"
            # Wait briefly for the monitor to exit HDR mode before switching OSD mode & syncing brightness
            (
              sleep 1.5
              set_osd_mode "${osdModeP3}"
              sleep 0.5
              ${scripts.sync-external-brightness} --force
            ) >/dev/null 2>&1 &
            ;;
          *)
            lua_cmd=$(printf 'hl.monitor({ %s, cm = "dp3", transform = %d })' \
              '${monitorBase}' "$transform")
            hyprctl eval "$lua_cmd" >/dev/null
            set_osd_mode "${osdModeP3}"
            ${scripts.nixos-notify} -u low -e -h string:synchronous:toggle-p3 "SDR P3 Enabled" "Switched LG 27GM950B-B to SDR Display P3"
            (
              sleep 0.5
              ${scripts.sync-external-brightness} --force
            ) >/dev/null 2>&1 &
            ;;
        esac
      '';
  };
}
