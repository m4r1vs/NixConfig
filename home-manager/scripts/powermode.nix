{
  pkgs,
  lib,
  config,
  systemArgs,
  scripts,
  helpers,
  host,
  ...
}: let
  hmCfg = config.home-manager.users.${systemArgs.username} or {};
  hasRainBlur = hmCfg.services.configured.rain-blur.enable or false;
  hasCpufreqHelper = config.configured.laptop.enable or false;
  cpufreqHelper = "${config.configured.laptop.cpufreqHelper}/bin/powermode-cpufreq";
  veryLightFreqGHz = let
    mhz = config.configured.laptop.veryLightMaxFreqKHz / 1000;
    whole = mhz / 1000;
    tenths = (mhz - whole * 1000) / 100;
  in "${toString whole}.${toString tenths} GHz";
  veryLightDetails =
    if hasCpufreqHelper
    then "${veryLightFreqGHz} cap, 60 Hz, visuals off"
    else "60 Hz, visuals off";
  veryLightTooltip =
    if hasCpufreqHelper
    then "Power saver · ${veryLightFreqGHz} cap · 60 Hz · visuals off"
    else "Power saver · 60 Hz · visuals off";
in {
  powermode = helpers.mkScript {
    name = "powermode";
    runtimeInputs =
      [
        pkgs.coreutils
        pkgs.jq
        pkgs.power-profiles-daemon
        pkgs.procps
      ]
      ++ lib.optionals (host.windowManager == "hyprland") [pkgs.hyprland];
    text =
      # bash
      ''
        # power-profiles-daemon has three profiles (performance, balanced, power-saver);
        # this marker distinguishes "very-light" from "light", which both use power-saver.
        STATE_FILE="''${XDG_RUNTIME_DIR:-/tmp}/powermode-very-light"

        # Waybar's custom/powermode module refreshes on SIGRTMIN+11.
        refresh_waybar() {
          pkill -RTMIN+11 -x '\.?waybar(-wrapped)?' || true
        }

        apply_cpufreq() {
          ${lib.optionalString hasCpufreqHelper ''
          /run/wrappers/bin/sudo -n ${cpufreqHelper} "$1" >/dev/null 2>&1 || true
        ''}
          : "$1"
        }

        current_mode() {
          local ppd
          ppd=$(powerprofilesctl get 2>/dev/null || echo "balanced")
          if [ "$ppd" = "power-saver" ] && [ -e "$STATE_FILE" ]; then
            echo "very-light"
          else
            if [ "$ppd" != "power-saver" ]; then
              rm -f "$STATE_FILE"
            fi
            echo "$ppd"
          fi
        }

        apply_hyprland() {
          ${lib.optionalString (host.windowManager == "hyprland") ''
          local mode="$1"
          if [ -z "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ]; then
            local sig
            sig=$(hyprctl instances -j 2>/dev/null | jq -r '.[0].instance // empty' || true)
            if [ -z "$sig" ]; then
              return 0
            fi
            export HYPRLAND_INSTANCE_SIGNATURE="$sig"
          fi

          local visuals="true"
          if [ "$mode" = "very-light" ]; then
            visuals="false"
          fi

          local blur_extra=""
          ${lib.optionalString hasRainBlur ''
            blur_extra=$("${scripts.rain-blur}" blur-lua "$mode" 2>/dev/null || printf ', variant = 0')
          ''}

          hyprctl eval "hl.config({ animations = { enabled = $visuals }, decoration = { blur = { enabled = $visuals$blur_extra }, shadow = { enabled = $visuals } } })" >/dev/null 2>&1 || return 0

          ${lib.optionalString hasRainBlur ''
            if [ "$mode" = "performance" ] || [ "$mode" = "auto" ]; then
              "${scripts.rain-blur}" sync --if-stale </dev/null >/dev/null 2>&1 &
            fi
          ''}

          local monitors_json
          monitors_json=$(hyprctl monitors -j 2>/dev/null) || return 0

          local name target_mode pos scale transform lua_extra
          while IFS=$'\t' read -r name target_mode pos scale transform; do
            [ -n "$name" ] || continue
            lua_extra=""
            if [ "$transform" != "0" ]; then
              lua_extra=", transform = $transform"
            fi
            hyprctl eval "hl.monitor({ output = \"$name\", mode = \"$target_mode\", position = \"$pos\", scale = $scale$lua_extra })" >/dev/null 2>&1 || true
          done < <(printf '%s\n' "$monitors_json" | jq -r --arg target_mode "$mode" '
            .[]
            | select((.disabled | not) and (.name | startswith("eDP-")))
            | . as $m
            | ("\(.width)x\(.height)@") as $prefix
            | [
                (.availableModes // [])[]
                | select(startswith($prefix))
                | capture("^(?<mode>.+@(?<hz>[0-9]+(?:\\.[0-9]+)?))Hz$")
                | { mode, hz: (.hz | tonumber) }
              ]
            | if length == 0 then empty else . end
            | (
                if $target_mode == "very-light" then
                  (map(select(.hz <= 60.5)) | max_by(.hz)) // min_by(.hz)
                else
                  max_by(.hz)
                end
              ) as $chosen
            | select((($chosen.hz - $m.refreshRate) | fabs) >= 0.5)
            | [$m.name, $chosen.mode, "\($m.x)x\($m.y)", ($m.scale | tostring), ($m.transform | tostring)]
            | @tsv
          ')
        ''}
          : "$1"
        }

        case "''${1-}" in
        performance)
          rm -f "$STATE_FILE"
          powerprofilesctl set performance
          apply_cpufreq restore
          apply_hyprland performance
          refresh_waybar
          ${scripts.nixos-notify} -u low -e -h string:synchronous:powermode-changed "Power Mode: Performance" "Max performance enabled"
          ;;
        auto)
          rm -f "$STATE_FILE"
          powerprofilesctl set balanced
          apply_cpufreq restore
          apply_hyprland auto
          refresh_waybar
          ${scripts.nixos-notify} -u low -e -h string:synchronous:powermode-changed "Power Mode: Auto" "Balanced power and performance"
          ;;
        light)
          rm -f "$STATE_FILE"
          powerprofilesctl set power-saver
          apply_cpufreq restore
          apply_hyprland light
          refresh_waybar
          ${scripts.nixos-notify} -u low -e -h string:synchronous:powermode-changed "Power Mode: Light" "Power saving enabled"
          ;;
        very-light)
          touch "$STATE_FILE"
          powerprofilesctl set power-saver
          apply_cpufreq cap
          apply_hyprland very-light
          refresh_waybar
          ${scripts.nixos-notify} -u low -e -h string:synchronous:powermode-changed "Power Mode: Very Light" "Maximum power saving (${veryLightDetails})"
          ;;
        apply)
          case "$(current_mode)" in
          very-light)
            apply_cpufreq cap
            apply_hyprland very-light
            ;;
          power-saver)
            apply_cpufreq restore
            apply_hyprland light
            ;;
          performance)
            apply_cpufreq restore
            apply_hyprland performance
            ;;
          *)
            apply_cpufreq restore
            apply_hyprland auto
            ;;
          esac
          refresh_waybar
          ;;
        query)
          current_mode
          ;;
        waybar)
          if [ "$(current_mode)" = "very-light" ]; then
            echo '{"text":"","class":"very-light","tooltip":"<b>Power Mode: Very Light</b>\n${veryLightTooltip}\n\nClick to change"}'
          else
            echo '{"text":"","class":"inactive"}'
          fi
          ;;
        *)
          echo "Usage: powermode {performance|auto|light|very-light|apply|query|waybar}"
          echo "Current mode: $(current_mode)"
          exit 1
          ;;
        esac
      '';
  };
}
