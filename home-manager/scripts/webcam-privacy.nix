{
  pkgs,
  lib,
  config,
  systemArgs,
  host,
  scripts,
  helpers,
  ...
}: let
  hmCfg = config.home-manager.users.${systemArgs.username} or {};
  meetingCfg = hmCfg.programs.configured.waybar.webcamMeetingMode or {};
  meetingEnabled = (!host.isDarwin) && (meetingCfg.enable or false);
  hasHeyComputer =
    (!host.isDarwin)
    && (hmCfg.programs.configured.hey-computer.enable or false);
  hasSwaync = hmCfg.services.configured.swaync.enable or false;
  hasOpenhue = hmCfg.programs.configured.openhue.enable or false;

  hcEnabled = meetingEnabled && hasHeyComputer;
  swayncCapable = meetingEnabled && hasSwaync;
  hueCapable = meetingEnabled && hasHeyComputer && hasOpenhue;
  anyMeetingHook = hcEnabled || swayncCapable || hueCapable;

  defaultMeetingDnd = swayncCapable && (meetingCfg.dnd or true);
  defaultMeetingHue = hueCapable && (meetingCfg.hue.enable or true);

  heyComputer = lib.optionalString hcEnabled (lib.getExe hmCfg.programs.hey-computer.package);
  waybarHeyComputer = lib.optionalString hcEnabled "${scripts.waybar-hey-computer}";
  proactiveBin = lib.optionalString hueCapable "${scripts.hey-computer-proactive}";
  swayncClient = lib.optionalString swayncCapable "${pkgs.swaynotificationcenter}/bin/swaync-client";
  openhueBin = lib.optionalString hueCapable "${pkgs.openhue-cli}/bin/openhue";
  hueRoom = meetingCfg.hue.room or "Marius' Room";
  hueLight = meetingCfg.hue.light or "Desk";
  hueBrightness = toString (meetingCfg.hue.brightness or 85);
in {
  # Long-running waybar module: prints the icon whenever a camera is in use.
  # inotify reports every open/close of /dev/video*; fuser then confirms the
  # state once per burst, instead of polling fuser (which walks /proc) every 2s.
  # When webcamMeetingMode is enabled, opening a camera also enters meeting mode
  # asynchronously (silencing hey-computer speech, optionally enabling SwayNC
  # DND, and brightening the Hue desk light at home) and restores every changed
  # setting when the camera closes or the script exits.
  webcam-privacy = helpers.mkScript {
    name = "webcam-privacy";
    runtimeInputs =
      [
        pkgs.coreutils
        pkgs.inotify-tools
        pkgs.psmisc
      ]
      ++ lib.optionals anyMeetingHook [
        pkgs.jq
        pkgs.util-linux
      ];
    text =
      # bash
      ''
        shopt -s nullglob

        DEV_DIR="''${WEBCAM_DEV_DIR:-/dev}"
        FUSER_BIN="''${WEBCAM_FUSER_BIN:-${pkgs.psmisc}/bin/fuser}"
        INOTIFYWAIT_BIN="''${WEBCAM_INOTIFYWAIT_BIN:-${pkgs.inotify-tools}/bin/inotifywait}"
        BURST_DEBOUNCE_SECS="''${WEBCAM_BURST_DEBOUNCE_SECS:-0.2}"

        devs=("$DEV_DIR"/video*)
        last="unset"
        inotify_pid=""
        inotify_fd=""

        camera_active() {
          (( ''${#devs[@]} )) && "$FUSER_BIN" -s "''${devs[@]}" 2>/dev/null
        }

        ${lib.optionalString anyMeetingHook ''
          MEETING_STATE_DIR="''${WEBCAM_MEETING_STATE_DIR:-''${XDG_RUNTIME_DIR:-/tmp}/webcam-meeting-state}"
          STATE_FILE="$MEETING_STATE_DIR/state.json"
          DESIRED_FILE="$MEETING_STATE_DIR/desired"
          LOCK_FILE="$MEETING_STATE_DIR/lock"
          KEEP_STATE_ON_EXIT=0
          CLEANED_UP=0

          ${lib.optionalString hcEnabled ''
            HEY_COMPUTER_BIN="''${WEBCAM_HEY_COMPUTER_BIN:-${heyComputer}}"
            WAYBAR_HEY_COMPUTER_BIN="''${WEBCAM_WAYBAR_HEY_COMPUTER_BIN:-${waybarHeyComputer}}"
          ''}
          ${lib.optionalString swayncCapable ''
            SWAYNC_CLIENT_BIN="''${WEBCAM_SWAYNC_CLIENT_BIN:-${swayncClient}}"
            DEFAULT_MEETING_DND=${lib.escapeShellArg (
              if defaultMeetingDnd
              then "1"
              else "0"
            )}
            MEETING_DND="''${WEBCAM_MEETING_DND:-$DEFAULT_MEETING_DND}"
          ''}
          ${lib.optionalString hueCapable ''
            PROACTIVE_BIN="''${WEBCAM_PROACTIVE_BIN:-${proactiveBin}}"
            OPENHUE_BIN="''${WEBCAM_OPENHUE_BIN:-${openhueBin}}"
            DEFAULT_MEETING_HUE=${lib.escapeShellArg (
              if defaultMeetingHue
              then "1"
              else "0"
            )}
            MEETING_HUE="''${WEBCAM_MEETING_HUE:-$DEFAULT_MEETING_HUE}"
            HUE_ROOM=${lib.escapeShellArg hueRoom}
            HUE_LIGHT=${lib.escapeShellArg hueLight}
            HUE_TARGET_BRIGHTNESS=${lib.escapeShellArg hueBrightness}
          ''}

          write_atomic() {
            local target="$1"
            local content="$2"
            local tmp
            install -d -m 700 "$MEETING_STATE_DIR" 2>/dev/null || return 1
            tmp=$(mktemp "$MEETING_STATE_DIR/.tmp.XXXXXX" 2>/dev/null) || return 1
            chmod 600 "$tmp" 2>/dev/null || true
            if printf '%s\n' "$content" >"$tmp" && mv -f "$tmp" "$target"; then
              return 0
            fi
            rm -f "$tmp" 2>/dev/null || true
            return 1
          }

          write_state_json() {
            local speak_was_on="$1"
            local dnd_was_off="$2"
            local hue_changed="$3"
            local hue_prev_on="$4"
            local hue_prev_bri="$5"
            local payload
            payload=$(jq -cn \
              --argjson speak "$speak_was_on" \
              --argjson dnd "$dnd_was_off" \
              --argjson hue_changed "$hue_changed" \
              --argjson hue_prev_on "$hue_prev_on" \
              --arg hue_prev_bri "$hue_prev_bri" \
              '{
                active: true,
                speak_was_on: $speak,
                dnd_was_off: $dnd,
                hue_changed: $hue_changed,
                hue_prev_on: $hue_prev_on,
                hue_prev_brightness: $hue_prev_bri
              }' 2>/dev/null) || return 0
            write_atomic "$STATE_FILE" "$payload" || true
          }

          enter_meeting_mode() {
            local speak_was_on="false"
            local dnd_was_off="false"
            local hue_changed="false"
            local hue_prev_on="false"
            local hue_prev_bri=""

            write_state_json "$speak_was_on" "$dnd_was_off" "$hue_changed" "$hue_prev_on" "$hue_prev_bri"

            ${lib.optionalString hcEnabled ''
            timeout 2 "$WAYBAR_HEY_COMPUTER_BIN" quiet-speech >/dev/null 2>&1 || true

            local speak_json speak_enabled
            speak_json=$(timeout 2 "$HEY_COMPUTER_BIN" speak status --json 2>/dev/null || true)
            speak_enabled=$(jq -r 'if type == "object" and .enabled == true then "true" else "false" end' <<<"$speak_json" 2>/dev/null || printf 'false')
            if [ "$speak_enabled" = "true" ]; then
              if timeout 2 "$HEY_COMPUTER_BIN" speak off >/dev/null 2>&1; then
                speak_was_on="true"
                write_state_json "$speak_was_on" "$dnd_was_off" "$hue_changed" "$hue_prev_on" "$hue_prev_bri"
                ${helpers.wakeHeyComputerWatcher}
              fi
            fi
          ''}

            ${lib.optionalString swayncCapable ''
            if [ "$MEETING_DND" = "1" ]; then
              local dnd_state
              dnd_state=$(timeout 2 "$SWAYNC_CLIENT_BIN" -sw -D 2>/dev/null || true)
              dnd_state="''${dnd_state//[[:space:]]/}"
              if [ "$dnd_state" = "false" ]; then
                if timeout 2 "$SWAYNC_CLIENT_BIN" -sw -dn >/dev/null 2>&1; then
                  dnd_was_off="true"
                  write_state_json "$speak_was_on" "$dnd_was_off" "$hue_changed" "$hue_prev_on" "$hue_prev_bri"
                fi
              fi
            fi
          ''}

            ${lib.optionalString hueCapable ''
            if [ "$MEETING_HUE" = "1" ]; then
              local loc light_json hue_info prev_on prev_bri should_bump
              loc=$(timeout 3 "$PROACTIVE_BIN" location 2>/dev/null || true)
              loc="''${loc//[[:space:]]/}"
              if [ "$loc" = "home" ]; then
                light_json=$(timeout 4 "$OPENHUE_BIN" get light --room "$HUE_ROOM" "$HUE_LIGHT" --json 2>/dev/null || true)
                hue_info=$(jq -r --argjson target "$HUE_TARGET_BRIGHTNESS" '
                  (if type == "array" then .[0] else . end)
                  | select(type == "object" and (.HueData | type) == "object")
                  | ((.HueData.on.on // false) == true) as $is_on
                  | (.HueData.dimming.brightness // 0) as $bri
                  | (if ($is_on | not) then true elif ($bri < $target) then true else false end) as $bump
                  | [($is_on | tostring), ($bri | tostring), ($bump | tostring)]
                  | @tsv
                ' <<<"$light_json" 2>/dev/null || true)
                if [ -n "$hue_info" ]; then
                  IFS=$'\t' read -r prev_on prev_bri should_bump <<<"$hue_info"
                  if [ "$should_bump" = "true" ]; then
                    if timeout 4 "$OPENHUE_BIN" set light --room "$HUE_ROOM" "$HUE_LIGHT" --on --brightness "$HUE_TARGET_BRIGHTNESS" >/dev/null 2>&1; then
                      hue_changed="true"
                      hue_prev_on="$prev_on"
                      hue_prev_bri="$prev_bri"
                      write_state_json "$speak_was_on" "$dnd_was_off" "$hue_changed" "$hue_prev_on" "$hue_prev_bri"
                    fi
                  fi
                fi
              fi
            fi
          ''}
          }

          exit_meeting_mode() {
            [ -f "$STATE_FILE" ] || return 0

            ${lib.optionalString hcEnabled ''
            local speak_was_on
            speak_was_on=$(jq -r 'if type == "object" and .speak_was_on == true then "true" else "false" end' "$STATE_FILE" 2>/dev/null || printf 'false')
            if [ "$speak_was_on" = "true" ]; then
              timeout 2 "$HEY_COMPUTER_BIN" speak on >/dev/null 2>&1 || true
              ${helpers.wakeHeyComputerWatcher}
            fi
          ''}

            ${lib.optionalString swayncCapable ''
            local dnd_was_off
            dnd_was_off=$(jq -r 'if type == "object" and .dnd_was_off == true then "true" else "false" end' "$STATE_FILE" 2>/dev/null || printf 'false')
            if [ "$dnd_was_off" = "true" ]; then
              timeout 2 "$SWAYNC_CLIENT_BIN" -sw -df >/dev/null 2>&1 || true
            fi
          ''}

            ${lib.optionalString hueCapable ''
            local hue_info hue_changed="false" hue_prev_on="false" hue_prev_bri=""
            hue_info=$(jq -r '
              select(type == "object")
              | [
                  ((.hue_changed // false) | tostring),
                  ((.hue_prev_on // false) | tostring),
                  (.hue_prev_brightness // "" | tostring)
                ]
              | @tsv
            ' "$STATE_FILE" 2>/dev/null || true)
            if [ -n "$hue_info" ]; then
              IFS=$'\t' read -r hue_changed hue_prev_on hue_prev_bri <<<"$hue_info"
            fi
            if [ "$hue_changed" = "true" ]; then
              if [ "$hue_prev_on" = "true" ]; then
                local bri_valid
                bri_valid=$(jq -rn --arg b "$hue_prev_bri" 'if ($b | tonumber? // 0) > 0 then "1" else "0" end' 2>/dev/null || printf '0')
                if [ "$bri_valid" = "1" ]; then
                  timeout 4 "$OPENHUE_BIN" set light --room "$HUE_ROOM" "$HUE_LIGHT" --on --brightness "$hue_prev_bri" >/dev/null 2>&1 || true
                else
                  timeout 4 "$OPENHUE_BIN" set light --room "$HUE_ROOM" "$HUE_LIGHT" --on >/dev/null 2>&1 || true
                fi
              else
                timeout 4 "$OPENHUE_BIN" set light --room "$HUE_ROOM" "$HUE_LIGHT" --off >/dev/null 2>&1 || true
              fi
            fi
          ''}

            rm -f "$STATE_FILE" 2>/dev/null || true
          }

          reconcile_meeting_mode() {
            install -d -m 700 "$MEETING_STATE_DIR" 2>/dev/null || return 0
            local lock_fd=""
            exec {lock_fd}>"$LOCK_FILE" 2>/dev/null || return 0
            if ! flock -w 10 "$lock_fd" 2>/dev/null; then
              exec {lock_fd}>&- 2>/dev/null || true
              return 0
            fi

            local iter=0 desired
            while [ "$iter" -lt 4 ]; do
              iter=$((iter + 1))
              desired="inactive"
              if [ -f "$DESIRED_FILE" ]; then
                desired=$(cat "$DESIRED_FILE" 2>/dev/null || printf 'inactive')
              fi

              if [ "$desired" = "active" ]; then
                if [ ! -f "$STATE_FILE" ]; then
                  enter_meeting_mode
                  continue
                fi
                break
              else
                if [ -f "$STATE_FILE" ]; then
                  exit_meeting_mode
                  continue
                fi
                break
              fi
            done

            exec {lock_fd}>&- 2>/dev/null || true
          }

          schedule_meeting_sync() {
            local target="$1"
            write_atomic "$DESIRED_FILE" "$target" || return 0
            (
              trap - EXIT TERM INT
              reconcile_meeting_mode
            ) </dev/null >/dev/null 2>&1 &
          }
        ''}

        on_exit() {
          ${lib.optionalString anyMeetingHook ''
          if [ "$CLEANED_UP" = "1" ]; then
            return 0
          fi
          CLEANED_UP=1
        ''}
          if [ -n "$inotify_pid" ]; then
            kill "$inotify_pid" 2>/dev/null || true
          fi
          if [ -n "$inotify_fd" ]; then
            exec {inotify_fd}<&- 2>/dev/null || true
          fi
          ${lib.optionalString anyMeetingHook ''
          if [ "$KEEP_STATE_ON_EXIT" != "1" ]; then
            local cur_desired=""
            if [ -f "$DESIRED_FILE" ]; then
              cur_desired=$(cat "$DESIRED_FILE" 2>/dev/null || true)
            fi
            if [ -f "$STATE_FILE" ] || [ "$cur_desired" = "active" ]; then
              write_atomic "$DESIRED_FILE" "inactive" || true
              reconcile_meeting_mode
            fi
          fi
        ''}
        }

        on_signal() {
          ${lib.optionalString anyMeetingHook ''
          KEEP_STATE_ON_EXIT=0
        ''}
          exit 0
        }

        trap on_exit EXIT
        trap on_signal TERM INT

        emit() {
          ${lib.optionalString anyMeetingHook ''local prev="$last"''}
          local state=""
          if camera_active; then
            state=" 󰄀"
          fi
          if [ "$state" != "$last" ]; then
            last="$state"
            printf '%s\n' "$state" || exit 0
            ${lib.optionalString anyMeetingHook ''
          if [ -n "$state" ]; then
            schedule_meeting_sync "active"
          elif [ "$prev" != "unset" ]; then
            schedule_meeting_sync "inactive"
          elif [ -f "$STATE_FILE" ]; then
            # Camera is inactive on startup, but a stale meeting state file
            # was left behind (e.g. after a crash); restore cleanly.
            write_atomic "$DESIRED_FILE" "inactive" || true
            reconcile_meeting_mode
          fi
        ''}
          fi
        }

        handle_delete_self() {
          ${lib.optionalString anyMeetingHook ''
          devs=("$DEV_DIR"/video*)
          if camera_active; then
            KEEP_STATE_ON_EXIT=1
          fi
        ''}
          exit 0
        }

        emit

        # No camera yet: wait for one, then exit so waybar restarts us (restart-interval)
        if (( ''${#devs[@]} == 0 )); then
          exec "$INOTIFYWAIT_BIN" -qq -e create --include 'video[0-9]+$' "$DEV_DIR"
        fi

        exec {inotify_fd}< <("$INOTIFYWAIT_BIN" -mq -e open,close,delete_self "''${devs[@]}")
        inotify_pid=$!

        while read -r -u "$inotify_fd" _ event; do
          # Camera unplugged: exit so waybar restarts us with the new device list
          if [[ "$event" == DELETE_SELF* ]]; then
            handle_delete_self
          fi
          # Apps probe devices briefly; drain the burst, then check once
          drain_event=""
          while read -r -t "$BURST_DEBOUNCE_SECS" -u "$inotify_fd" _ drain_event; do
            if [[ "$drain_event" == DELETE_SELF* ]]; then
              handle_delete_self
            fi
          done
          emit
        done
      '';
  };
}
