/*
Rofi `-modi` menu for hey-computer schedules (`rofi-launch schedules`,
launched via "Hey Computer Schedules" desktop entry).

Lists declarative schedules (Morning Brief, Pre-Daily Brief, Weekly Distill)
and agent-created schedules/reminders, with in-place controls and direct
inspection in `hey-computer-viewer`.

Keybindings (configured in `rofi-launch.nix`, avoiding `rofi.nix`'s global
`Alt+{h,j,k,l,e,y}` navigation chords):
- `Enter` : open Schedule Inspector + latest output in `hey-computer-viewer`
- `Alt+r` : trigger schedule run now, wake Waybar, refresh in place
- `Alt+p` : pause / resume schedule in place (preserving selection)
- `Alt+x` : remove unmanaged schedule (or toast if managed in NixConfig)
- `Alt+m` : open per-schedule Actions Submenu
*/
{
  pkgs,
  lib,
  config,
  systemArgs,
  scripts,
  helpers,
  ...
}: let
  hcCopy = helpers.heyComputerCopy;
  heyComputer = lib.getExe config.home-manager.users.${systemArgs.username}.programs.hey-computer.package;
in {
  rofi-hey-computer-schedules = helpers.mkScript {
    name = "rofi-hey-computer-schedules";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnused
      pkgs.jq
      pkgs.procps
      pkgs.systemd
    ];
    text =
      # bash
      ''
        state_file="''${XDG_RUNTIME_DIR:-/tmp}/rofi-hc-schedules-state.json"

        ${helpers.heyComputerMenu {
          notify = scripts.nixos-notify;
          tag = "hey-computer-schedules";
          timeout = 3000;
        }}
        ${helpers.rofiRows}

        fetch_state() {
          local raw=""
          if raw=$(${heyComputer} schedule list --all --json 2>/dev/null) \
            && printf '%s' "$raw" | jq -e 'type == "array"' >/dev/null 2>&1; then
            write_state "$raw"
            return 0
          fi
          write_state "[]"
          return 1
        }

        schedule_title() {
          local name="$1"
          if [ -f "$state_file" ]; then
            jq -r --arg name "$name" '
              ${helpers.heyComputerScheduleJq}
              .[] | select(.name == $name) | schedule_title(.title)
            ' "$state_file" 2>/dev/null | head -n 1 || printf '%s' "$name"
          else
            printf '%s' "$name"
          fi
        }

        schedule_field() {
          local name="$1"
          local expr="$2"
          if [ -f "$state_file" ]; then
            jq -r --arg name "$name" ".[] | select(.name == \$name) | ($expr)" "$state_file" 2>/dev/null | head -n 1 || true
          fi
        }

        open_viewer_schedule() {
          local name="$1"
          nohup ${pkgs.systemd}/bin/systemd-run --user --scope --quiet --collect -- \
            ${heyComputer} view --schedule "$name" </dev/null >/dev/null 2>&1 &
        }

        open_viewer_overview() {
          nohup ${pkgs.systemd}/bin/systemd-run --user --scope --quiet --collect -- \
            ${heyComputer} view --schedules </dev/null >/dev/null 2>&1 &
        }

        open_viewer_turn() {
          local turn_id="$1"
          nohup ${pkgs.systemd}/bin/systemd-run --user --scope --quiet --collect -- \
            ${heyComputer} view --turn-id "$turn_id" </dev/null >/dev/null 2>&1 &
        }

        run_schedule_now() {
          local name="$1"
          local title
          title=$(schedule_title "$name")
          if ${heyComputer} schedule run "$name" >/dev/null 2>&1; then
            wake_watcher
            notify_low "${hcCopy.schedulesTitle}" "Triggered: ''${title}" "nix-mascot-with-clock"
          else
            notify_low "${hcCopy.schedulesTitle}" "Could not trigger ''${title} (is ${hcCopy.app} running?)" "nix-mascot-panicked"
          fi
        }

        toggle_schedule_enabled() {
          local name="$1"
          local title enabled
          title=$(schedule_title "$name")
          enabled=$(schedule_field "$name" '(.enabled // false) | tostring')
          if [ "$enabled" = "true" ]; then
            if ${heyComputer} schedule pause "$name" >/dev/null 2>&1; then
              wake_watcher
              notify_low "${hcCopy.schedulesTitle}" "${hcCopy.paused}: ''${title}" "nix-mascot-with-clock"
            else
              notify_low "${hcCopy.schedulesTitle}" "Failed to pause ''${title}" "nix-mascot-panicked"
            fi
          else
            if ${heyComputer} schedule resume "$name" >/dev/null 2>&1; then
              wake_watcher
              notify_low "${hcCopy.schedulesTitle}" "${hcCopy.resumed}: ''${title}" "nix-mascot-with-clock"
            else
              notify_low "${hcCopy.schedulesTitle}" "Failed to resume ''${title}" "nix-mascot-panicked"
            fi
          fi
        }

        remove_schedule() {
          local name="$1"
          local title managed
          title=$(schedule_title "$name")
          managed=$(schedule_field "$name" '(.managed // false) | tostring')
          if [ "$managed" = "true" ]; then
            notify_low "${hcCopy.schedulesTitle}" "Managed in NixConfig — use Alt+p to pause" "nix-mascot-with-clock"
            return 1
          fi
          if ${heyComputer} schedule remove "$name" >/dev/null 2>&1; then
            wake_watcher
            notify_low "${hcCopy.schedulesTitle}" "${hcCopy.deleted}: ''${title}" "nix-mascot-with-clock"
            return 0
          fi
          notify_low "${hcCopy.schedulesTitle}" "Failed to delete ''${title}" "nix-mascot-panicked"
          return 1
        }

        render_schedules_menu() {
          local keep_sel="''${1:-false}"
          ${helpers.rofiLayout "schedules"}
          rofi_menu list "$keep_sel"

          local count="0" enabled_count="0" paused_count="0"
          if [ -f "$state_file" ]; then
            count=$(jq -r 'length' "$state_file" 2>/dev/null || printf '0')
            enabled_count=$(jq -r '[.[] | select(.enabled != false)] | length' "$state_file" 2>/dev/null || printf '0')
            paused_count=$((count - enabled_count))
          fi

          if [ "$count" -gt 0 ]; then
            local summary="''${enabled_count} active"
            if [ "$paused_count" -gt 0 ]; then
              summary="''${summary}, ''${paused_count} paused"
            fi
            printf '\000prompt\037%s\n' "$summary"
            jq -r '
              ${helpers.heyComputerJq}
              ${helpers.heyComputerScheduleJq}
              ${helpers.rofiRowJq}
              # The name of an icon, and lines of text for the view
              def lines($name; $time):
                "<span font=\"SFProDisplay Nerd Font Semi-Bold 12.75\">\(trunc($name; 28) | @html)&#10;</span>"
                + "<span font=\"SFProDisplay Nerd Font Bold \(if ($time | length) > 12 then 19 else 28.5 end)\">\($time | @html)</span>";
              def fmt_epoch($v):
                if $v == null then ""
                else
                  (if $v > 100000000000 then ($v / 1000) else $v end)
                  | floor
                  | strflocaltime("%b %d %H:%M")
                end;

              .[]
              | (.name // "") as $name
              | schedule_title(clean(.title)) as $title
              | ((.running // false) == true) as $running
              | (.enabled != false) as $enabled
              | ((.managed // false) == true) as $managed
              | (.consecutive_failures // 0) as $fails
              | (.last_status // "") as $last_st
              | (.mode // "") as $mode
              | clean(.human_schedule // .schedule_spec // "") as $spec
              | (
                  if $running then "working"
                  elif ($fails > 0 or $last_st == "failed") then "failed"
                  elif ($enabled | not) then "pause"
                  elif schedule_icon($name) != null then $name
                  elif ($mode == "reminder" or .max_runs == 1 or ((.schedule_spec // "") | startswith("in ") or startswith("at "))) then "reminder"
                  else "schedule"
                  end
                ) as $icon
              | (
                  if ($enabled | not) then ""
                  elif (.next_run_relative // "") != "" then clean(.next_run_relative)
                  elif (.next_run_local // "") != "" then clean(.next_run_local)
                  elif .next_run_at != null then fmt_epoch(.next_run_at)
                  else ""
                  end
                ) as $next
              | (
                  if $running then "Running"
                  elif ($enabled | not) then "${hcCopy.paused}"
                  elif $fails > 0 then "Failing ×\($fails)"
                  elif $last_st == "failed" then "Failed"
                  elif $next != "" then $next
                  else "Active"
                  end
                ) as $time
              | (
                  if $last_st == "" then ""
                  elif $last_st == "completed" then "last ok"
                  else "last \($last_st)"
                  end
                ) as $last
              | (if $fails > 0 or $last_st == "failed" then $next else $last end) as $also
              | clean("\($name) \($title) \(.schedule_spec // "") \($spec) \(if $managed then "managed nixconfig" else "custom agent" end) \($time) \(if $enabled then "active" else "paused" end) \($last_st) \(.profile // "") \((.prompt // "")[0:120])") as $meta
              | rofi_row($icon; $title; ([$spec, $also] | dots); $meta; "sched:\($name)")
                + "\u001fdisplay\u001f" + lines($title; $time)
              | rofi_state(if $running then "active" else "" end)
            ' "$state_file" 2>/dev/null || true
          else
            printf '\000prompt\037No schedules found\n'
            printf '\000theme\037listview { columns: 1; }\n'
          fi

          rofi_row window "All ${hcCopy.schedules}" "In ${hcCopy.app}" info overview meta "all schedules overview hey computer" \
            display "<span font='SFProDisplay Nerd Font Semi-Bold 12.75'>All ${hcCopy.schedules}&#10;</span><span font='SFProDisplay Nerd Font Bold 28.5'>Open</span>"
        }

        render_schedule_submenu() {
          local name="$1"
          local title enabled managed latest_turn_id spec icon
          title=$(schedule_title "$name")
          enabled=$(schedule_field "$name" '(.enabled // false) | tostring')
          managed=$(schedule_field "$name" '(.managed // false) | tostring')
          latest_turn_id=$(schedule_field "$name" '.latest_turn_id // ""')
          spec=$(schedule_field "$name" '.human_schedule // .schedule_spec // ""')
          icon=schedule
          if [ "$enabled" != "true" ]; then
            icon=pause
          elif [[ -n "''${rofi_icons[$name]:-}" && "$managed" = "true" ]]; then
            icon="$name"
          elif [ "$(schedule_field "$name" '(.mode == "reminder" or .max_runs == 1) | tostring')" = "true" ]; then
            icon=reminder
          fi
          if [ "''${#title}" -gt 38 ]; then
            title="''${title:0:38}…"
          fi

          ${helpers.rofiLayout "schedules-actions"}
          rofi_menu "sched-menu:$name" false
          if [ "$(schedule_field "$name" '(.running // false) | tostring')" = "true" ]; then
            rofi_subject working active "$title" "Running" "$spec"
          elif [ "$enabled" = "true" ]; then
            rofi_subject "$icon" "" "$title" "Active" "$spec"
          else
            rofi_subject "$icon" "" "$title" "${hcCopy.paused}" "$spec"
          fi

          rofi_row window "${hcCopy.openInApp}" "Details and latest output" info "act-open:$name"
          rofi_row run "Run Now" "" info "act-run:$name"
          if [ "$enabled" = "true" ]; then
            rofi_row pause "${hcCopy.pause} Schedule" "" info "act-toggle:$name"
          else
            rofi_row run "${hcCopy.resume} Schedule" "" info "act-toggle:$name"
          fi
          if [ -n "$latest_turn_id" ] && [ "$latest_turn_id" != "null" ]; then
            rofi_row conversation "Open Latest Turn" "#$latest_turn_id" info "act-latest:$latest_turn_id"
          fi
          if [ "$managed" != "true" ]; then
            rofi_row delete "${hcCopy.delete} Schedule" "" info "act-remove:$name"
          fi
          rofi_row back "Back" "" info back
        }

        retv="''${ROFI_RETV:-0}"
        info="''${ROFI_INFO:-}"

        # Initial invocation
        if [ "$retv" -eq 0 ]; then
          fetch_state || true
          render_schedules_menu "false"
          exit 0
        fi

        # Custom keybinds:
        # ROFI_RETV=10 -> kb-custom-1 (Alt+r): Run now and refresh in place
        if [ "$retv" -eq 10 ]; then
          case "$info" in
          sched:*)
            run_schedule_now "''${info#sched:}"
            fetch_state || true
            render_schedules_menu "true"
            exit 0
            ;;
          *)
            render_schedules_menu "true"
            exit 0
            ;;
          esac
        fi

        # ROFI_RETV=11 -> kb-custom-2 (Alt+p): Toggle pause/resume in place
        if [ "$retv" -eq 11 ]; then
          case "$info" in
          sched:*)
            toggle_schedule_enabled "''${info#sched:}"
            fetch_state || true
            render_schedules_menu "true"
            exit 0
            ;;
          *)
            render_schedules_menu "true"
            exit 0
            ;;
          esac
        fi

        # ROFI_RETV=12 -> kb-custom-3 (Alt+x): Remove unmanaged schedule (or toast if managed)
        if [ "$retv" -eq 12 ]; then
          case "$info" in
          sched:*)
            if remove_schedule "''${info#sched:}"; then
              fetch_state || true
              render_schedules_menu "false"
            else
              render_schedules_menu "true"
            fi
            exit 0
            ;;
          *)
            render_schedules_menu "true"
            exit 0
            ;;
          esac
        fi

        # ROFI_RETV=13 -> kb-custom-4 (Alt+m): Open Schedule Submenu
        if [ "$retv" -eq 13 ]; then
          case "$info" in
          sched:*)
            render_schedule_submenu "''${info#sched:}"
            exit 0
            ;;
          *)
            render_schedules_menu "true"
            exit 0
            ;;
          esac
        fi

        # Standard selection (ROFI_RETV == 1)
        case "$info" in
        sched:*)
          open_viewer_schedule "''${info#sched:}"
          exit 0
          ;;
        overview)
          open_viewer_overview
          exit 0
          ;;
        back)
          fetch_state || true
          render_schedules_menu "false"
          exit 0
          ;;
        act-open:*)
          open_viewer_schedule "''${info#act-open:}"
          exit 0
          ;;
        act-run:*)
          run_schedule_now "''${info#act-run:}"
          fetch_state || true
          render_schedules_menu "false"
          exit 0
          ;;
        act-toggle:*)
          sched_name="''${info#act-toggle:}"
          toggle_schedule_enabled "$sched_name"
          fetch_state || true
          render_schedule_submenu "$sched_name"
          exit 0
          ;;
        act-latest:*)
          open_viewer_turn "''${info#act-latest:}"
          exit 0
          ;;
        act-remove:*)
          if remove_schedule "''${info#act-remove:}"; then
            fetch_state || true
            render_schedules_menu "false"
          else
            render_schedule_submenu "''${info#act-remove:}"
          fi
          exit 0
          ;;
        *)
          exit 0
          ;;
        esac
      '';
  };
}
