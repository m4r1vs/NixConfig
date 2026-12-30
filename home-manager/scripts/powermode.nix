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
  batterySampler =
    pkgs.writers.writePython3 "powermode-battery-sample" {
      flakeIgnore = ["E501" "W503"];
    } ''
      import fcntl
      import json
      import os
      import sys
      import time

      MODE_MAP = {
          "performance": "performance",
          "auto": "auto",
          "balanced": "auto",
          "light": "light",
          "power-saver": "light",
          "very-light": "very-light",
      }
      MAX_AGE_SECS = 4 * 3600
      MAX_SAMPLES = 48
      SEGMENT_GAP_SECS = 25 * 60
      MIN_DT_SECS = 60
      MAX_DT_SECS = 1800
      MIN_RATE = 0.2
      MAX_RATE = 100.0
      EWMA_HORIZON_SECS = 7200.0


      def read_text(path):
          try:
              with open(path, "r", encoding="utf-8") as handle:
                  return handle.read().strip()
          except OSError:
              return None


      def read_float(path):
          raw = read_text(path)
          if raw is None:
              return None
          try:
              return float(raw)
          except ValueError:
              return None


      def read_battery(sysfs):
          try:
              entries = sorted(os.listdir(sysfs))
          except OSError:
              return None
          for name in entries:
              if not name.startswith("BAT"):
                  continue
              base = os.path.join(sysfs, name)
              cap = read_float(os.path.join(base, "capacity"))
              if cap is None:
                  continue
              pct = max(0.0, min(100.0, cap))
              for now_name, full_name in (("energy_now", "energy_full"), ("charge_now", "charge_full")):
                  now_val = read_float(os.path.join(base, now_name))
                  full_val = read_float(os.path.join(base, full_name))
                  if now_val is not None and full_val is not None and full_val > 0 and (now_val > 0 or cap == 0):
                      precise = max(0.0, min(100.0, 100.0 * now_val / full_val))
                      if abs(precise - pct) <= 5.0:
                          pct = round(precise, 2)
                      break
              status = read_text(os.path.join(base, "status")) or ""
              charging = status != "Discharging"
              return pct, charging
          return None


      def load_state(path):
          try:
              with open(path, "r", encoding="utf-8") as handle:
                  data = json.load(handle)
              if not isinstance(data, dict):
                  return {"samples": [], "modes": {}}
              samples = data.get("samples")
              modes = data.get("modes")
              return {
                  "samples": samples if isinstance(samples, list) else [],
                  "modes": modes if isinstance(modes, dict) else {},
              }
          except (OSError, ValueError):
              return {"samples": [], "modes": {}}


      def write_atomic(path, data):
          parent = os.path.dirname(path)
          if parent:
              os.makedirs(parent, mode=0o700, exist_ok=True)
              try:
                  os.chmod(parent, 0o700)
              except OSError:
                  pass
          tmp = f"{path}.{os.getpid()}.new"
          payload = json.dumps(data, separators=(",", ":")).encode("utf-8")
          fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
          try:
              os.write(fd, payload)
              os.fsync(fd)
          finally:
              os.close(fd)
          os.replace(tmp, path)


      def main():
          if len(sys.argv) < 2:
              return
          mode = MODE_MAP.get(sys.argv[1].strip())
          if not mode:
              return
          sysfs = os.environ.get("POWERMODE_SYSFS") or "/sys/class/power_supply"
          reading = read_battery(sysfs)
          if reading is None:
              return
          pct, charging = reading

          state_path = os.environ.get("POWERMODE_BATTERY_STATE")
          if not state_path:
              state_home = os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state")
              state_path = os.path.join(state_home, "powermode", "battery.json")

          parent = os.path.dirname(state_path)
          if parent:
              os.makedirs(parent, mode=0o700, exist_ok=True)
              try:
                  os.chmod(parent, 0o700)
              except OSError:
                  pass

          now_env = os.environ.get("POWERMODE_NOW")
          ts = int(now_env) if now_env and now_env.lstrip("-").isdigit() else int(time.time())

          lock_path = f"{state_path}.lock"
          lock_fd = os.open(lock_path, os.O_WRONLY | os.O_CREAT, 0o600)
          try:
              fcntl.flock(lock_fd, fcntl.LOCK_EX)
              state = load_state(state_path)
              samples = [
                  s for s in state["samples"]
                  if isinstance(s, dict)
                  and isinstance(s.get("ts"), int)
                  and isinstance(s.get("pct"), (int, float))
                  and isinstance(s.get("mode"), str)
                  and isinstance(s.get("charging"), bool)
              ]
              modes = state["modes"]

              if samples:
                  prev = samples[-1]
                  prev_mode = MODE_MAP.get(prev["mode"], prev["mode"])
                  dt = ts - prev["ts"]
                  dpct = float(prev["pct"]) - pct
                  if (
                      not prev["charging"]
                      and not charging
                      and prev_mode == mode
                      and MIN_DT_SECS <= dt <= MAX_DT_SECS
                      and dpct > 0.0
                  ):
                      rate = dpct * 3600.0 / dt
                      if MIN_RATE <= rate <= MAX_RATE:
                          cur = modes.get(mode)
                          if (
                              isinstance(cur, dict)
                              and isinstance(cur.get("pct_per_hour"), (int, float))
                              and isinstance(cur.get("observed_secs"), int)
                              and cur["observed_secs"] > 0
                          ):
                              old_secs = cur["observed_secs"]
                              old_rate = float(cur["pct_per_hour"])
                              alpha = dt / min(float(old_secs + dt), EWMA_HORIZON_SECS)
                              new_rate = old_rate * (1.0 - alpha) + rate * alpha
                              modes[mode] = {
                                  "pct_per_hour": round(new_rate, 4),
                                  "observed_secs": old_secs + dt,
                              }
                          else:
                              modes[mode] = {
                                  "pct_per_hour": round(rate, 4),
                                  "observed_secs": dt,
                              }

              entry = {"ts": ts, "pct": pct, "mode": mode, "charging": charging}
              if charging:
                  samples = [entry]
              else:
                  if (
                      not samples
                      or samples[-1]["charging"]
                      or ts < samples[-1]["ts"]
                      or (ts - samples[-1]["ts"]) > SEGMENT_GAP_SECS
                  ):
                      samples = [entry]
                  elif (
                      (ts - samples[-1]["ts"]) < 5
                      and MODE_MAP.get(samples[-1]["mode"], samples[-1]["mode"]) == mode
                      and float(samples[-1]["pct"]) == pct
                  ):
                      samples[-1] = entry
                  else:
                      samples.append(entry)
                  cutoff = ts - MAX_AGE_SECS
                  samples = [s for s in samples if not s["charging"] and s["ts"] >= cutoff][-MAX_SAMPLES:]

              write_atomic(state_path, {"samples": samples, "modes": modes})
          finally:
              fcntl.flock(lock_fd, fcntl.LOCK_UN)
              os.close(lock_fd)


      if __name__ == "__main__":
          main()
    '';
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

        # Best-effort non-blocking battery drain sample hook so mode transition timestamps are captured cleanly
        sample_battery() {
          "${batterySampler}" "$1" </dev/null >/dev/null 2>&1 &
        }

        case "''${1-}" in
        performance)
          rm -f "$STATE_FILE"
          powerprofilesctl set performance
          apply_cpufreq restore
          apply_hyprland full
          resume_assistant_services
          refresh_waybar
          sample_battery performance
          notify_mode -n nix-mascot-turbo -e -h string:synchronous:powermode-changed "Power Mode: Performance" "Max performance enabled"
          ;;
        auto)
          rm -f "$STATE_FILE"
          powerprofilesctl set balanced
          apply_cpufreq restore
          apply_hyprland full
          resume_assistant_services
          refresh_waybar
          sample_battery auto
          notify_mode -e -h string:synchronous:powermode-changed "Power Mode: Auto" "Balanced power and performance"
          ;;
        light)
          rm -f "$STATE_FILE"
          powerprofilesctl set power-saver
          apply_cpufreq restore
          apply_hyprland full
          resume_assistant_services
          refresh_waybar
          sample_battery light
          notify_mode -n nix-mascot-power-saving -e -h string:synchronous:powermode-changed "Power Mode: Light" "Power saving enabled"
          ;;
        very-light)
          touch "$STATE_FILE"
          powerprofilesctl set power-saver
          apply_cpufreq cap
          apply_hyprland very-light
          refresh_waybar
          sample_battery very-light
          notify_mode -n nix-mascot-power-saving -e -h string:synchronous:powermode-changed "Power Mode: Very Light" "Maximum power saving (${veryLightDetails})"
          pause_assistant_services
          ;;
        sample)
          profile=$(active_profile) || exit 0
          mode=$(current_mode "$profile")
          "${batterySampler}" "$mode"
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
          echo "Usage: powermode [--quiet] {performance|auto|light|very-light|apply|query|sample|waybar}"
          echo "Current mode: $(current_mode)"
          exit 1
          ;;
        esac
      '';
  };
}
