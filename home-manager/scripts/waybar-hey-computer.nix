/*
Waybar custom/hey-computer module script (replaces custom/os-logo on hosts with
hey-computer enabled, and backs the custom/hey-computer menu bar item of DarwinShims on macOS).

Strictly display + hover-tooltip only (`watch` for Waybar, `once` / default for
DarwinShims):
- Needs attention: shows `󵀀` and lists pending questions in tooltip
- Speaking: shows `󰕾`
- Active/queued threads: the glasses look around, with per-thread tooltip
- Otherwise (idle / locked / starting / down): no icon, only the shape that the
  style of the bar puts behind it
`once` always has the glasses, and adds the number of threads.

The glasses are U+F5000..U+F5003 of the font "Hey Computer Icons" (`pkgs.hey-computer-icons`).
The menu bar item on macOS shows an image instead, see modules/waybar/default.nix.

Subcommands:
- `once` (default): fast one-shot single-line JSON output (`text`, `tooltip`, `class`, `alt`)
- `quiet-speech`: stops ongoing TTS audio only (`hey-computer speak stop`), never cancels threads
- `toggle-speak`: toggles `present.speak` and wakes watcher
- `watch`: continuous JSON emitter for Waybar
*/
{
  pkgs,
  lib,
  config,
  systemArgs,
  helpers,
  host,
  ...
}: let
  hcCopy = helpers.heyComputerCopy;
  hmCfg = config.home-manager.users.${systemArgs.username};
  heyComputer = lib.getExe hmCfg.programs.hey-computer.package;
  wakeEnabled = hmCfg.programs.configured.npu-dictate.wake.enable or false;
  npuDictate = lib.optionalString wakeEnabled (lib.getExe hmCfg.programs.npu-dictate.package);
in {
  waybar-hey-computer = helpers.mkScript {
    name = "waybar-hey-computer";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
      pkgs.procps
    ];
    text =
      # bash
      ''
        wake_watcher() {
          ${
          if host.isDarwin
          then helpers.menubarSignal 11
          else helpers.wakeHeyComputerWatcher
        }
        }

        query_wake_label() {
          ${
          if wakeEnabled
          then ''
            local wake_state
            wake_state=$(${npuDictate} wake status 2>/dev/null || true)
            case "$wake_state" in
            armed | listening | thinking | speaking | followup)
              printf 'wake on'
              ;;
            muted)
              printf 'wake muted'
              ;;
            paused_mic_busy)
              printf 'wake paused'
              ;;
            esac
          ''
          else ":"
        }
        }

        render_status() {
          local frame="$1"
          local wake_label="$2"
          local one_shot="$3"
          local status_json
          status_json=$(timeout 3 ${heyComputer} status --json 2>/dev/null || true)
          if [ -z "$status_json" ] || ! jq -e 'type == "object"' >/dev/null 2>&1 <<<"$status_json"; then
            status_json='{"agent":"offline","active_threads":[],"queued_threads":0,"needs_attention_count":0,"speak":false,"speaking":false}'
          fi

          jq -r --arg frame "$frame" --arg wake "$wake_label" --arg one_shot "$one_shot" '
            def clean($s): ($s // "" | gsub("[[:cntrl:]]+"; " ") | sub("^ +"; "") | sub(" +$"; ""));
            def fmt_elapsed($sec):
              (($sec // 0) | floor) as $s |
              if $s < 0 then "0s"
              elif $s < 60 then "\($s)s"
              elif $s < 3600 then "\($s / 60 | floor)m\($s % 60)s"
              else "\($s / 3600 | floor)h\(($s % 3600) / 60 | floor)m"
              end;
            def fmt_thread:
              (.conversation_id // .turn_id) as $cid
              | clean(.profile // "") as $prof
              | fmt_elapsed(.elapsed_secs // 0) as $el
              | (if ($prof | length) > 0 then "\($prof) · \($el)" else $el end) as $meta
              | clean(.title // "(untitled)") as $title
              | clean(.latest_status // "") as $st
              | clean(.pending_question.question // "") as $q
              | if .status == "needs_attention" then
                  "#\($cid) [${hcCopy.needsInputBadge}]: \(if ($q | length) > 0 then $q else $title end)"
                else
                  "#\($cid) [\($meta)] \($title)\(if ($st | length) > 0 then " — \($st)" else "" end)"
                end;

            def shown($icon; $count):
              if $one_shot != "1" then $icon elif $count > 0 then " \($icon) \($count) " else " \($icon) " end;

            (.agent // "down") as $agent
            | (.active_threads // []) as $threads
            | (.queued_threads // 0) as $queued
            | (($threads | length) + $queued) as $active_count
            | (.needs_attention_count // 0) as $needs_att
            | (.speaking // false) as $speaking
            | (.speak // false) as $speak
            | (
                [
                  ($threads[] | fmt_thread),
                  (if $queued > 0 then "+\($queued) queued" else empty end)
                ] | join("\n")
              ) as $thread_lines
            | (
                [
                  (if $speak then "spoken answers on" else empty end),
                  (if ($wake | length) > 0 then $wake else empty end)
                ] | join(" · ")
              ) as $footer
            | if $needs_att > 0 then
                "needs_attention",
                ({
                  text: shown("󵀀"; if $active_count > 1 then $active_count else 0 end),
                  class: "needs-attention",
                  alt: "needs-attention",
                  tooltip: (
                    [
                      "${hcCopy.app}: \($needs_att) ${hcCopy.needsInputBadge}",
                      $thread_lines,
                      (if ($footer | length) > 0 then $footer else empty end)
                    ] | map(select(length > 0)) | join("\n")
                  )
                } | tojson)
              elif $speaking then
                "speaking",
                ({
                  text: shown("󰕾"; $active_count),
                  class: "speaking",
                  alt: "speaking",
                  tooltip: (
                    [
                      "${hcCopy.app}: speaking",
                      $thread_lines,
                      (if ($footer | length) > 0 then $footer else empty end)
                    ] | map(select(length > 0)) | join("\n")
                  )
                } | tojson)
              elif $active_count > 0 then
                "active",
                ({
                  text: shown(if ($threads | length) > 0 then $frame else "󵀀" end; $active_count),
                  class: "thinking",
                  alt: "thinking",
                  tooltip: (
                    [
                      $thread_lines,
                      (if ($footer | length) > 0 then $footer else empty end)
                    ] | map(select(length > 0)) | join("\n")
                  )
                } | tojson)
              else
                "idle",
                ({
                  # Waybar hides the module if it is empty
                  text: (if $one_shot == "1" then " 󵀀 " else " " end),
                  class: "idle",
                  alt: (
                    if $agent == "locked" then "locked"
                    elif $agent == "starting" then "starting"
                    elif ($agent == "offline" or $agent == "down") then "offline"
                    else "idle"
                    end
                  ),
                  tooltip: (
                    if $agent == "locked" then
                      "${hcCopy.app}: keyring locked…\(if ($footer | length) > 0 then " · \($footer)" else "" end)"
                    elif $agent == "starting" then
                      "${hcCopy.app}: starting…"
                    elif ($agent == "offline" or $agent == "down") then
                      "${hcCopy.app}: offline"
                    elif ($footer | length) > 0 then
                      "${hcCopy.app}: \($footer)"
                    else
                      "<b>${hcCopy.app}</b>\nReady"
                    end
                  )
                } | tojson)
              end
          ' <<<"$status_json" 2>/dev/null || printf 'idle\n{"text":"%s","class":"idle","alt":"idle","tooltip":"${hcCopy.app}"}\n' "$([ "$one_shot" = 1 ] && printf ' 󵀀 ' || printf ' ')"
        }

        case "''${1-}" in
        quiet-speech)
          ${heyComputer} speak stop >/dev/null 2>&1 || true
          wake_watcher
          ;;
        toggle-speak)
          if speak_json=$(${heyComputer} speak toggle --json 2>/dev/null); then
            enabled=$(jq -r '.enabled // false' <<<"$speak_json" 2>/dev/null || printf 'false')
            if [ "$enabled" = "true" ]; then
              ${heyComputer} notify --urgency low --icon nix-mascot-with-microphone "Spoken answers on" || true
            else
              ${heyComputer} notify --urgency low --icon nix-mascot-muted "Spoken answers off" || true
            fi
          fi
          wake_watcher
          ;;
        once | "")
          wake_label=$(query_wake_label)
          rendered=$(render_status "󵀁" "$wake_label" "1")
          {
            IFS= read -r _
            IFS= read -r json_line
          } <<<"$rendered"
          printf '%s\n' "$json_line"
          ;;
        watch)
          sleep_pid=""
          cleanup() {
            if [ -n "$sleep_pid" ]; then
              kill "$sleep_pid" 2>/dev/null || true
            fi
            exit 0
          }
          trap cleanup TERM INT HUP PIPE
          wake_dirty=1
          wake_tick=0
          cached_wake_label=""
          trap 'wake_dirty=1; if [ -n "$sleep_pid" ]; then kill "$sleep_pid" 2>/dev/null || true; fi' USR1

          frames=("󵀁" "󵀂" "󵀃" "󵀂")
          frame_idx=0
          last_line=""

          emit() {
            if [ "$1" != "$last_line" ]; then
              printf '%s\n' "$1" || exit 0
              last_line="$1"
            fi
          }

          sleep_interruptible() {
            sleep "$1" &
            sleep_pid=$!
            wait "$sleep_pid" 2>/dev/null || true
            sleep_pid=""
          }

          while true; do
            if [ "$wake_dirty" = "1" ] || [ "$wake_tick" -ge 10 ]; then
              cached_wake_label=$(query_wake_label)
              wake_dirty=0
              wake_tick=0
            else
              wake_tick=$((wake_tick + 1))
            fi

            rendered=$(render_status "''${frames[$frame_idx]}" "$cached_wake_label" "0")

            {
              IFS= read -r mode
              IFS= read -r json_line
            } <<<"$rendered"

            case "$mode" in
            needs_attention)
              frame_idx=0
              emit "$json_line"
              sleep_interruptible 0.5
              ;;
            speaking)
              frame_idx=0
              emit "$json_line"
              sleep_interruptible 0.3
              ;;
            active)
              emit "$json_line"
              frame_idx=$(((frame_idx + 1) % ''${#frames[@]}))
              sleep_interruptible 0.5
              ;;
            *)
              frame_idx=0
              emit "$json_line"
              sleep_interruptible 0.5
              ;;
            esac
          done
          ;;
        esac
      '';
  };
}
