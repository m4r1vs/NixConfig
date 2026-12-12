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
  monitorBase = lg.luaFields;
  monitorDualBase = lg.luaFieldsDualMode;
  sdrMode = lg.modes.sdr;
  dualModeFallback = lg.dualMode.mode;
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
                | if length > 0 then
                    .[0]
                    | ${lg.jqDualModeVars}
                    | "\(.name)\t\(.colorManagementPreset // "srgb")\t\(.transform // 0)\t\($is_dual_mode)\t\($dual_mode)"
                  else empty end
              ' \
            || true
        )

        if [ -z "$monitor_info" ]; then
          ${scripts.nixos-notify} -u low -i ${../../assets/nix-flake/with-monitor.png} -e -h string:synchronous:toggle-p3 "P3 Display not connected"
          exit 0
        fi

        IFS=$'\t' read -r connector preset transform is_dual_mode dual_mode <<< "$monitor_info"

        if [ "$is_dual_mode" = "1" ]; then
          active_base='${monitorDualBase}'
          active_mode="$dual_mode"
          [ "$active_mode" != "-" ] || active_mode="${dualModeFallback}"
        else
          active_base='${monitorBase}'
          active_mode="${sdrMode}"
        fi

        ${helpers.ddcI2cBus}

        set_osd_mode() {
          local mode="$1"
          local bus
          bus=$(find_i2c_bus "$connector" || true)
          if [ -n "$bus" ]; then
            if ! ddcutil --bus "$bus" --permit-unknown-feature --noverify --sleep-multiplier .4 setvcp 15 "$mode" >/dev/null 2>&1; then
              invalidate_i2c_bus "$connector"
            fi
          fi
        }

        case "$preset" in
          dp3 | dcip3)
            lua_cmd=$(printf 'hl.monitor({ %s, mode = "%s", cm = "srgb", transform = %d })' \
              "$active_base" "$active_mode" "$transform")
            hyprctl eval "$lua_cmd" >/dev/null
            set_osd_mode "${osdModeSrgb}"
            ${scripts.nixos-notify} -u low -i ${../../assets/nix-flake/with-monitor.png} -e -h string:synchronous:toggle-p3 "SDR sRGB Enabled" "Switched LG 27GM950B-B to SDR sRGB"
            (
              sleep 0.5
              ${scripts.sync-external-brightness} --force
            ) >/dev/null 2>&1 &
            ;;
          hdr | hdredid)
            lua_cmd=$(printf 'hl.config({ render = { use_fp16 = 0 } }); hl.monitor({ %s, mode = "%s", cm = "dp3", transform = %d })' \
              "$active_base" "$active_mode" "$transform")
            hyprctl eval "$lua_cmd" >/dev/null
            ${lib.optionalString hasHyprsunset "${scripts.nightlight} sync >/dev/null 2>&1 || true"}
            ${scripts.nixos-notify} -u low -i ${../../assets/nix-flake/with-monitor.png} -e -h string:synchronous:toggle-p3 "SDR P3 Enabled" "Switched LG 27GM950B-B to SDR Display P3"
            # Wait briefly for the monitor to exit HDR mode before switching OSD mode & syncing brightness
            (
              sleep 1.5
              set_osd_mode "${osdModeP3}"
              sleep 0.5
              ${scripts.sync-external-brightness} --force
            ) >/dev/null 2>&1 &
            ;;
          *)
            lua_cmd=$(printf 'hl.monitor({ %s, mode = "%s", cm = "dp3", transform = %d })' \
              "$active_base" "$active_mode" "$transform")
            hyprctl eval "$lua_cmd" >/dev/null
            set_osd_mode "${osdModeP3}"
            ${scripts.nixos-notify} -u low -i ${../../assets/nix-flake/with-monitor.png} -e -h string:synchronous:toggle-p3 "SDR P3 Enabled" "Switched LG 27GM950B-B to SDR Display P3"
            (
              sleep 0.5
              ${scripts.sync-external-brightness} --force
            ) >/dev/null 2>&1 &
            ;;
        esac
      '';
  };
}
