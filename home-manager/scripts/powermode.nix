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
  hcCopy = helpers.heyComputerCopy;
  hmCfg = config.home-manager.users.${systemArgs.username} or {};
  hasCpufreqHelper = config.configured.laptop.enable or false;
  hasHeyComputer =
    (!host.isDarwin)
    && (hmCfg.programs.configured.hey-computer.enable or false);
  hcMode = hmCfg.programs.configured.hey-computer.mode or "daemon";
  hasNpuDictate =
    (!host.isDarwin)
    && (hmCfg.programs.configured.npu-dictate.enable or false);
  assistantUnits =
    lib.optionals hasHeyComputer (
      if hcMode == "node"
      then [
        "hey-computer-node.service"
        "hey-computer-tts.service"
      ]
      else [
        "hey-computer.service"
        "hey-computer-tts.service"
        "hey-computer-messenger-bridge.service"
      ]
    )
    ++ lib.optionals hasNpuDictate [
      "npu-dictate.service"
    ];
  hasAssistantServices = assistantUnits != [];
  assistantUnitsShell = lib.concatMapStringsSep " " lib.escapeShellArg assistantUnits;
  cpufreqHelper = "${config.configured.laptop.cpufreqHelper}/bin/powermode-cpufreq";
  veryLightFreqGHz = let
    mhz = config.configured.laptop.veryLightMaxFreqKHz / 1000;
    whole = mhz / 1000;
    tenths = (mhz - whole * 1000) / 100;
  in "${toString whole}.${toString tenths} GHz";
  veryLightDetails = lib.concatStringsSep ", " (
    lib.optional hasCpufreqHelper "${veryLightFreqGHz} cap"
    ++ ["60 Hz" "visuals off"]
    ++ lib.optional hasHeyComputer "${hcCopy.ai} paused"
  );
  veryLightTooltip = lib.concatStringsSep " · " (
    ["Power saver"]
    ++ lib.optional hasCpufreqHelper "${veryLightFreqGHz} cap"
    ++ ["60 Hz" "visuals off"]
    ++ lib.optional hasHeyComputer "${hcCopy.ai} paused"
  );
in {
  powermode = helpers.mkScript {
    name = "powermode";
    runtimeInputs =
      [
        pkgs.coreutils
        pkgs.jq
        pkgs.power-profiles-daemon
        pkgs.procps
        pkgs.systemd
      ]
      ++ lib.optionals (host.windowManager == "hyprland") [pkgs.hyprland];
    text =
      # bash
      ''
        # power-profiles-daemon has three profiles (performance, balanced, power-saver);
        # this marker distinguishes "very-light" from "light", which both use power-saver.
        STATE_FILE="''${XDG_RUNTIME_DIR:-/tmp}/powermode-very-light"
        ${lib.optionalString hasAssistantServices ''
          # Records which assistant user units were active before entering very-light
          # mode so leaving very-light only restarts units that were running before.
          STOPPED_UNITS_FILE="''${XDG_RUNTIME_DIR:-/tmp}/powermode-stopped-units"
        ''}

        # Waybar's custom/powermode module refreshes on SIGRTMIN+11.
        refresh_waybar() {
          ${helpers.waybarSignal "RTMIN+11"}
        }
        ${lib.optionalString (host.windowManager == "hyprland") helpers.hyprEnv}

        apply_cpufreq() {
          ${lib.optionalString hasCpufreqHelper ''
          /run/wrappers/bin/sudo -n ${cpufreqHelper} "$1" >/dev/null 2>&1 || true
        ''}
          : "$1"
        }

        pause_assistant_services() {
          ${lib.optionalString hasAssistantServices ''
          local units=(${assistantUnitsShell})
          local active=()
          local unit
          for unit in "''${units[@]}"; do
            if systemctl --user is-active --quiet "$unit" 2>/dev/null; then
              active+=("$unit")
            fi
          done
          if [ ! -e "$STOPPED_UNITS_FILE" ]; then
            local tmp
            tmp=$(mktemp "''${STOPPED_UNITS_FILE}.XXXXXX")
            if [ "''${#active[@]}" -gt 0 ]; then
              printf '%s\n' "''${active[@]}" >"$tmp"
            fi
            mv -f "$tmp" "$STOPPED_UNITS_FILE"
          fi
          if [ "''${#active[@]}" -gt 0 ]; then
            systemctl --user stop "''${active[@]}" >/dev/null 2>&1 || true
            ${lib.optionalString hasHeyComputer helpers.wakeHeyComputerWatcher}
          fi
        ''}
          :
        }

        resume_assistant_services() {
          ${lib.optionalString hasAssistantServices ''
          if [ ! -e "$STOPPED_UNITS_FILE" ]; then
            return 0
          fi
          local units=()
          local unit
          while IFS= read -r unit || [ -n "$unit" ]; do
            [ -n "$unit" ] || continue
            units+=("$unit")
          done <"$STOPPED_UNITS_FILE"
          rm -f "$STOPPED_UNITS_FILE"
          if [ "''${#units[@]}" -gt 0 ]; then
            for unit in "''${units[@]}"; do
              systemctl --user start "$unit" >/dev/null 2>&1 || true
            done
            ${lib.optionalString hasHeyComputer helpers.wakeHeyComputerWatcher}
          fi
        ''}
          :
        }

        # powerprofilesctl is a Python program that takes 0.1 s, and the menu has no tiles until then
        active_profile() {
          local answer
          answer=$(busctl --system get-property org.freedesktop.UPower.PowerProfiles /org/freedesktop/UPower/PowerProfiles org.freedesktop.UPower.PowerProfiles ActiveProfile) || return 1
          # s "balanced"
          answer=''${answer#s \"}
          echo "''${answer%\"}"
        }

        current_mode() {
          local ppd
          ppd=''${1:-$(active_profile 2>/dev/null || echo "balanced")}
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
          ensure_hypr_env
          if [ -z "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ]; then
            return 0
          fi

          local visuals="true"
          if [ "$mode" = "very-light" ]; then
            visuals="false"
          fi

          hyprctl eval "hl.config({ animations = { enabled = $visuals }, decoration = { blur = { enabled = $visuals }, shadow = { enabled = $visuals } } })" >/dev/null 2>&1 || return 0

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

        QUIET=0
        while [ "$#" -gt 0 ]; do
          case "$1" in
          -q | --quiet)
            QUIET=1
            shift
            ;;
          *)
            break
            ;;
          esac
        done

        notify_mode() {
          [ "$QUIET" -eq 1 ] && return 0
          ${scripts.nixos-notify} -u low "$@" || true
        }

        case "''${1-}" in
        performance)
          rm -f "$STATE_FILE"
          powerprofilesctl set performance
          apply_cpufreq restore
          apply_hyprland full
          resume_assistant_services
          refresh_waybar
          notify_mode -n nix-mascot-turbo -e -h string:synchronous:powermode-changed "Power Mode: Performance" "Max performance enabled"
          ;;
        auto)
          rm -f "$STATE_FILE"
          powerprofilesctl set balanced
          apply_cpufreq restore
          apply_hyprland full
          resume_assistant_services
          refresh_waybar
          notify_mode -e -h string:synchronous:powermode-changed "Power Mode: Auto" "Balanced power and performance"
          ;;
        light)
          rm -f "$STATE_FILE"
          powerprofilesctl set power-saver
          apply_cpufreq restore
          apply_hyprland full
          resume_assistant_services
          refresh_waybar
          notify_mode -n nix-mascot-power-saving -e -h string:synchronous:powermode-changed "Power Mode: Light" "Power saving enabled"
          ;;
        very-light)
          touch "$STATE_FILE"
          powerprofilesctl set power-saver
          apply_cpufreq cap
          apply_hyprland very-light
          refresh_waybar
          notify_mode -n nix-mascot-power-saving -e -h string:synchronous:powermode-changed "Power Mode: Very Light" "Maximum power saving (${veryLightDetails})"
          pause_assistant_services
          ;;
        apply)
          if [ "$(current_mode)" = "very-light" ]; then
            apply_cpufreq cap
            apply_hyprland very-light
            refresh_waybar
            pause_assistant_services
          else
            apply_cpufreq restore
            apply_hyprland full
            resume_assistant_services
            refresh_waybar
          fi
          ;;
        query)
          # Not "balanced" if the daemon does not answer
          profile=$(active_profile) || exit 1
          current_mode "$profile"
          ;;
        waybar)
          if [ "$(current_mode)" = "very-light" ]; then
            echo '{"text":"","class":"very-light","tooltip":"<b>Power Mode: Very Light</b>\n${veryLightTooltip}\n\nClick to change"}'
          else
            echo '{"text":"","class":"inactive"}'
          fi
          ;;
        *)
          echo "Usage: powermode [--quiet] {performance|auto|light|very-light|apply|query|waybar}"
          echo "Current mode: $(current_mode)"
          exit 1
          ;;
        esac
      '';
  };
}
