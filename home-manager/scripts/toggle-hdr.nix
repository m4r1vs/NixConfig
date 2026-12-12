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
  hdrMode = lg.modes.hdr;
  dualModeFallback = lg.dualMode.mode;
  hmCfg = config.home-manager.users.${systemArgs.username} or {};
  hasHyprsunset = hmCfg.services.configured.hyprsunset.enable or false;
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
        ${helpers.hyprEnv}
        ensure_hypr_env

        monitor_info=$(
          hyprctl monitors -j 2>/dev/null \
            | jq -r --arg desc "${monitorDesc}" '
                [.[] | select(.description == $desc and (.disabled | not))]
                | if length > 0 then
                    .[0]
                    | ${lg.jqDualModeVars}
                    | "\(.colorManagementPreset // "srgb")\t\(.transform // 0)\t\($is_dual_mode)\t\($dual_mode)"
                  else empty end
              ' \
            || true
        )

        if [ -z "$monitor_info" ]; then
          ${scripts.nixos-notify} -u low -i ${../../assets/nix-flake/with-monitor.png} -e -h string:synchronous:toggle-hdr "HDR Display not connected"
          exit 0
        fi

        IFS=$'\t' read -r preset transform is_dual_mode dual_mode <<< "$monitor_info"

        if [ "$is_dual_mode" = "1" ]; then
          active_base='${monitorDualBase}'
          active_sdr_mode="$dual_mode"
          [ "$active_sdr_mode" != "-" ] || active_sdr_mode="${dualModeFallback}"
          active_hdr_mode="$active_sdr_mode"
          hdr_refresh_label="330Hz"
        else
          active_base='${monitorBase}'
          active_sdr_mode="${sdrMode}"
          active_hdr_mode="${hdrMode}"
          hdr_refresh_label="${lg.hdrRefreshLabel}"
        fi

        case "$preset" in
          hdr | hdredid)
            lua_cmd=$(printf 'hl.config({ render = { use_fp16 = 0 } }); hl.monitor({ %s, mode = "%s", cm = "srgb", transform = %d })' \
              "$active_base" "$active_sdr_mode" "$transform")
            hyprctl eval "$lua_cmd" >/dev/null
            ${lib.optionalString hasHyprsunset "${scripts.nightlight} sync >/dev/null 2>&1 || true"}
            ${scripts.nixos-notify} -u low -i ${../../assets/nix-flake/with-monitor.png} -e -h string:synchronous:toggle-hdr "HDR Disabled" "Switched LG 27GM950B-B to SDR"
            # Wait briefly for the monitor to exit HDR mode before syncing SDR brightness via DDC/CI
            (
              sleep 1.5
              ${scripts.sync-external-brightness} --force
            ) >/dev/null 2>&1 &
            ;;
          *)
            lua_cmd=$(printf 'hl.config({ render = { use_fp16 = 2 } }); hl.monitor({ %s, mode = "%s", cm = "hdr", transform = %d })' \
              "$active_base" "$active_hdr_mode" "$transform")
            hyprctl eval "$lua_cmd" >/dev/null
            ${lib.optionalString hasHyprsunset "${scripts.nightlight} sync >/dev/null 2>&1 || true"}
            ${scripts.nixos-notify} -u low -i ${../../assets/nix-flake/with-monitor.png} -e -h string:synchronous:toggle-hdr "HDR Enabled" "Switched LG 27GM950B-B to HDR ($hdr_refresh_label)"
            # Wait briefly for the monitor to enter HDR mode before syncing hybrid HDR brightness
            (
              sleep 1.5
              ${scripts.sync-external-brightness} --force
            ) >/dev/null 2>&1 &
            ;;
        esac
      '';
  };
}
