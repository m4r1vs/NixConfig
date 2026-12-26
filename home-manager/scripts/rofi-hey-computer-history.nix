/*
Rofi `-modi` menu for hey-computer conversation history and active threads
(`SUPER + SHIFT + a`, `rofi-launch history`).

Keybindings (configured in `rofi-launch.nix`, avoiding `rofi.nix`'s global
`Alt+{h,j,k,l,e,y}` navigation chords):
- `Enter`  : open thread (live-attached for active threads) in `hey-computer-viewer`
- `Alt+r`  : reply to selected thread/conversation (on macOS in the app's prompt)
- `Alt+c`  : copy answer (past chat) or active thread prompt
- `Alt+x`  : cancel selected active/queued thread (`hey-computer cancel --id <cid>`) and refresh
- `Alt+m`  : open per-item Actions Submenu
- `Alt+i`  : copy thread/turn ID (`#<cid>` or `#<cid> (turn #<tid>)`)
*/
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
  heyComputer = lib.getExe config.home-manager.users.${systemArgs.username}.programs.hey-computer.package;
  # The icon of a thread, by its state, schedule and origin
  rowIconJq = ''
    ${helpers.heyComputerScheduleJq}
    def row_icon:
      (.origin // "typed") as $origin
      | (.schedule_name // "") as $sched
      | if .status == "failed" or .status == "cancelled" then "failed"
        elif schedule_icon($sched) != null then $sched
        elif $origin == "distill" then "distill"
        elif $origin == "schedule" or $origin == "schedule_script" or $sched != "" then "schedule"
        elif $origin == "voice" then "voice"
        else "typed"
        end;
  '';
  # What is said about an active thread
  activeJq = ''
    def active_state:
      if .status == "needs_attention" then "urgent" elif .status == "queued" then "" else "active" end;
    def active_icon: {urgent: "question", active: "working"}[active_state] // "schedule";
    def active_label: {urgent: "${hcCopy.needsInput}", active: "Working"}[active_state] // "Queued";
    def active_detail:
      trunc(if .status == "needs_attention" then .pending_question.question elif .status == "queued" then "" else .latest_status end; 68);
  '';
in {
  rofi-hey-computer-history = helpers.mkScript {
    name = "rofi-hey-computer-history";
    runtimeInputs =
      [
        pkgs.coreutils
        pkgs.gnused
        pkgs.jq
        pkgs.procps
      ]
      ++ lib.optional (!host.isDarwin) pkgs.systemd;
    text =
      # bash
      ''
        ${
          if host.isDarwin
          then ''
            base_dir="''${XDG_RUNTIME_DIR:-''${TMPDIR:-/tmp}}"
            state_file="''${base_dir%/}/rofi-hc-history-state-$(id -u).json"
          ''
          else ''
            state_file="''${XDG_RUNTIME_DIR:-/tmp}/rofi-hc-history-state.json"
          ''
        }

        ${helpers.heyComputerMenu {
          notify = scripts.nixos-notify;
          tag = "hey-computer-history";
        }}
        ${helpers.rofiRows}
        ${lib.optionalString host.isDarwin ''
          wake_watcher() {
            ${helpers.menubarSignal 11}
          }
        ''}

        # Fetch history JSON directly from `hey-computer history --json`.
        fetch_state() {
          local raw=""
          local now_ms
          now_ms=$(($(date +%s) * 1000))

          if raw=$(${heyComputer} history --limit 60 --include-failed --json 2>/dev/null) \
            && printf '%s' "$raw" | jq -e 'type == "object" and (.items | type == "array")' >/dev/null 2>&1; then
            write_state "$raw"
            return 0
          fi

          # Empty state (e.g. history.db not initialized yet)
          local empty_json
          empty_json=$(jq -cn --argjson now_ms "$now_ms" '{
            now_ms: $now_ms,
            active_threads: [],
            items: []
          }')
          write_state "$empty_json"
          return 0
        }

        open_viewer_turn() {
          local turn_id="$1"
          shift || true
          ${
          if host.isDarwin
          then ''
            nohup ${heyComputer} view --turn-id "$turn_id" "$@" </dev/null >/dev/null 2>&1 &
          ''
          else ''
            nohup ${pkgs.systemd}/bin/systemd-run --user --scope --quiet --collect -- \
              ${heyComputer} view --turn-id "$turn_id" "$@" </dev/null >/dev/null 2>&1 &
          ''
        }
        }

        ${lib.optionalString (!host.isDarwin) ''
          # A conversation as {title, state, icon, label, detail}, by its ID or that
          # of a turn, and what jq makes of it
          conversation() {
            jq -r --argjson id "$1" '
              ${helpers.heyComputerJq}
              ${helpers.rofiRowJq}
              ${rowIconJq}
              ${activeJq}
              def named: trunc(.title // .request_preview // .request // ""; 38);
              [
                ((.active_threads // [])[]
                  | select(.conversation_id == $id or (.turn_id // .id) == $id)
                  | {title: named, state: active_state, icon: active_icon, label: active_label, detail: active_detail}),
                ((.items // [])[]
                  | select(.conversation_id == $id or (.latest_turn_id // .id) == $id)
                  | {title: named, state: "", icon: row_icon, label: "", detail: ""})
              ][0] // {title: "", state: "", icon: "typed", label: "", detail: ""}
              | '"$2" "$state_file" 2>/dev/null || true
          }
        ''}

        ${
          if host.isDarwin
          then ''
            launch_ask() {
              local reply_id="''${1:-}"
              nohup ${helpers.heyComputerViewer} --ask \
                ''${reply_id:+--reply-to "$reply_id" --placeholder "Reply to #$reply_id…"} \
                </dev/null >/dev/null 2>&1 &
            }

            launch_steer() {
              nohup ${helpers.heyComputerViewer} --ask --reply-to "$1" --steer --placeholder "Steer #$1…" \
                </dev/null >/dev/null 2>&1 &
            }
          ''
          else ''
            # Invoke rofi directly (not via scripts.rofi-launch) to avoid a Nix derivation cycle with rofi-launch.
            launch_ask() {
              HEY_COMPUTER_REPLY_TO="''${1:-}" \
                HEY_COMPUTER_INTERRUPT="''${2:-}" \
                HEY_COMPUTER_CONTEXT=$(conversation "''${1:-0}" .title) \
                after_rofi ${pkgs.rofi}/bin/rofi -modi ask:${scripts.rofi-ask} -show ask
            }

            launch_steer() {
              launch_ask "$1" 1
            }
          ''
        }

        launch_rofi_schedules() {
          ${
          if host.isDarwin
          then ''
            nohup ${heyComputer} view --schedules </dev/null >/dev/null 2>&1 &
          ''
          else ''
            after_rofi ${pkgs.rofi}/bin/rofi -i \
              -kb-custom-1 "Alt+r" \
              -kb-custom-2 "Alt+p" \
              -kb-custom-3 "Alt+x" \
              -kb-custom-4 "Alt+m" \
              -modi schedules:${scripts.rofi-hey-computer-schedules} \
              -show schedules
          ''
        }
        }

        copy_prompt_for_id() {
          local kind="$1"
          local turn_id="$2"
          local prompt_text=""

          if [ -f "$state_file" ]; then
            if [ "$kind" = "active" ]; then
              prompt_text=$(jq -r --argjson id "$turn_id" '
                (.active_threads // [])[] | select(((.turn_id // .id) // -1) == $id) | (.request // .title // "")
              ' "$state_file" 2>/dev/null | head -n 1 || true)
            else
              prompt_text=$(jq -r --argjson id "$turn_id" '
                (.items // [])[] | select((.latest_turn_id // .id // -1) == $id) | (.request // .title // "")
              ' "$state_file" 2>/dev/null | head -n 1 || true)
            fi
          fi

          # Prefer full untruncated request from `recall --id --json` if available
          local full_req=""
          if full_req=$(${heyComputer} recall --id "$turn_id" --json 2>/dev/null | jq -r '.request // ""' 2>/dev/null) \
            && [ -n "$full_req" ]; then
            prompt_text="$full_req"
          fi

          if [ -n "$prompt_text" ]; then
            printf '%s' "$prompt_text" | ${helpers.clipboard.copy}
            notify_low "${hcCopy.app}" "Copied prompt" "nix-mascot-with-clipboard"
          else
            notify_low "${hcCopy.app}" "No prompt found" "nix-mascot-confused"
          fi
        }

        copy_answer_for_id() {
          local turn_id="$1"
          local ans=""
          if ans=$(${heyComputer} recall --id "$turn_id" --json 2>/dev/null | jq -r '.answer // ""' 2>/dev/null) \
            && [ -n "$ans" ]; then
            printf '%s' "$ans" | ${helpers.clipboard.copy}
            notify_low "${hcCopy.app}" "Copied answer" "nix-mascot-with-clipboard"
          else
            notify_low "${hcCopy.app}" "No answer to copy" "nix-mascot-confused"
          fi
        }

        copy_id_for_entry() {
          local cid="$1"
          local tid="$2"
          local ref=""
          if [ -n "$cid" ] && [ -n "$tid" ] && [ "$cid" != "$tid" ]; then
            ref="#''${cid} (turn #''${tid})"
          elif [ -n "$cid" ]; then
            ref="#''${cid}"
          elif [ -n "$tid" ]; then
            ref="#''${tid}"
          fi
          if [ -n "$ref" ]; then
            printf '%s' "$ref" | ${helpers.clipboard.copy}
            notify_low "${hcCopy.app}" "Copied conversation ID" "nix-mascot-with-clipboard"
          fi
        }

        render_main_menu() {
          local keep_sel="''${1:-false}"
          if [ ! -f "$state_file" ]; then
            fetch_state
          fi

          local active_count item_count
          active_count=$(jq -r '(.active_threads // []) | length' "$state_file" 2>/dev/null || printf '0')
          item_count=$(jq -r '(.items // []) | length' "$state_file" 2>/dev/null || printf '0')

          ${
          if host.isDarwin
          then ''
            printf '\000data\037main\n'
            printf '\000no-custom\037true\n'
            printf '\000keep-selection\037%s\n' "$keep_sel"

            set_placeholder "${hcCopy.searchConversationsPlaceholder}"
            case "''${ROFI_DATA:-}" in
              # Instead of the submenu's. rofi ignores an empty message
              *-menu:*) set_message " " ;;
            esac
          ''
          else ''
            ${helpers.rofiLayout "history"}
            rofi_menu main "$keep_sel"
          ''
        }

          # Pinned top section: active & queued threads in daemon order
          if [ "$active_count" -gt 0 ]; then
            jq -r '
              ${helpers.heyComputerJq}
              ${helpers.rofiRowJq}
              ${rowIconJq}
              ${lib.optionalString (!host.isDarwin) activeJq}

              (.active_threads // [])[]
              | ((.conversation_id // .id) | tostring) as $cid
              | ((.turn_id // .id) | tostring) as $tid
              | (.status // "running") as $st
              | (.project_slug // "") as $proj
              | (if $proj != "" then "[\($proj)] " else "" end) as $proj_badge
              | trunc(.title // .request // "(untitled)"; 56) as $title
              | clean(.request // .title // "") as $full_req
              | trunc(.latest_status // ""; 44) as $status_tail
              | trunc(.pending_question.question // ""; 52) as $question_tail
              | (if $st == "needs_attention" then $question_tail elif $st == "queued" then "" else $status_tail end) as $tail
              | clean("active conversation thread \($st) needs input \(.profile // "") \($proj) #\($cid) #\($tid) \($full_req) \($status_tail) \($question_tail)") as $meta
              ${
          if host.isDarwin
          then ''| rofi_row(row_icon; "\($proj_badge)\($title)\(if $tail != "" then "  —  \($tail)" else "" end)"; "Ongoing"; $meta; "active:\($cid):\($tid)")''
          else ''
            | active_state as $state
            | rofi_row(active_icon; $title; ([active_label, $proj, active_detail] | dots); $meta; "active:\($cid):\($tid)")
            | rofi_state($state)
          ''
        }
            ' "$state_file" 2>/dev/null || true
          fi

          # Chronological thread-grouped past chats
          if [ "$item_count" -gt 0 ]; then
            jq -r '
              ${helpers.heyComputerJq}
              ${helpers.rofiRowJq}
              ${rowIconJq}

              (.items // [])[]
              | ((.latest_turn_id // .id) | tostring) as $tid
              | ((.conversation_id // .latest_turn_id // .id) | tostring) as $cid
              | (.origin // "typed") as $origin
              | (.lane // "thread") as $lane
              | (.status // "completed") as $status
              | (.schedule_name // "") as $sched
              | (.profile // "") as $prof
              | (.project_slug // "") as $proj
              | (if ($proj | length) > 0 then "[\($proj)] " else "" end) as $proj_badge
              | (.updated_at_ms // .finished_at_ms // .created_at_ms // 0) as $ts
              | (
                  if (.local_date // "") != "" then .local_date
                  elif (.date // "") != "" then .date
                  elif $ts > 0 then (($ts / 1000) | floor | strflocaltime("%Y-%m-%d"))
                  else ""
                  end
                ) as $date
              | trunc(.title // .request_preview // .request // "(untitled)"; 52) as $title
              | clean(.answer_preview // .snippet // "") as $raw_prev
              | trunc($raw_prev; 58) as $prev
              | (.turn_count // 1) as $turns
              | (.widget_count // 0) as $widgets
              | (if $turns > 1 then "  💬 \($turns)" else "" end) as $turn_badge
              | (
                  if $status == "failed" or $status == "cancelled" then
                    ""
                  elif ($prev | length) > 0 then
                    "  —  \($prev)"
                  elif $widgets > 0 then
                    "  —  [\($widgets) widget\(if $widgets == 1 then "" else "s" end)]"
                  else
                    ""
                  end
                ) as $tail
              | clean("#\($cid) #\($tid) \($origin) \($lane) \($prof) \($status) \($sched) \($proj) \($date) \(.title // .request // "") \($raw_prev)") as $meta
              ${
          if host.isDarwin
          then ''| rofi_row(row_icon; "\($proj_badge)\($title)\($tail)\($turn_badge)"; ""; $meta; "chat:\($cid):\($tid)")''
          else ''
            | [
                ({failed: "Failed", cancelled: "Cancelled"}[$status]),
                fmt_rel($ts; now * 1000),
                $proj,
                (if $turns > 1 then "\($turns) turns" else "" end),
                (if $status == "failed" or $status == "cancelled" then ""
                 elif $raw_prev != "" then trunc($raw_prev; 90)
                 elif $widgets > 0 then "\($widgets) widget\(if $widgets == 1 then "" else "s" end)"
                 else "" end)
              ] as $about
            | rofi_row(row_icon; $title; ($about | dots); $meta; "chat:\($cid):\($tid)")
          ''
        }
            ' "$state_file" 2>/dev/null || true
          elif [ "$active_count" -eq 0 ]; then
            ${
          if host.isDarwin
          then ''rofi_row ask "${hcCopy.askPlaceholder}  (no conversations yet)" "" info open-ask''
          else ''
            printf '\000theme\037num-filtered-rows { enabled: false; }\n'
            rofi_row ask "${hcCopy.askPlaceholder}" "No conversations yet" info open-ask
          ''
        }
            rofi_row schedule "${hcCopy.schedules}…" "" info open-schedules
          fi
        }

        ${
          if host.isDarwin
          then ''
            render_active_submenu() {
              local cid="$1"
              local tid="$2"
              local title=""
              if [ -f "$state_file" ]; then
                title=$(jq -r --argjson cid "$cid" --argjson tid "$tid" '
                  (.active_threads // [])[]
                  | select(((.conversation_id // -1) == $cid) or ((.turn_id // .id // -1) == $tid))
                  | (.title // .request // "")
                  | gsub("[[:cntrl:]]+"; " ")
                  | .[0:48]
                ' "$state_file" 2>/dev/null | head -n 1 || true)
              fi

              printf '\000data\037active-menu:%s:%s\n' "$cid" "$tid"
              printf '\000no-custom\037true\n'
              printf '\000keep-selection\037false\n'
              set_placeholder "Conversation action…"
              set_message "Conversation #''${cid}''${title:+ • $title}"

              rofi_row window "${hcCopy.openLiveInApp}" "" info "active-open:$tid"
              rofi_row reply "Reply" "Queue Follow-up" info "active-reply:$cid"
              rofi_row steer "Steer Now" "Interrupt & Redirect" info "active-steer:$cid"
              rofi_row stop "Cancel Conversation" "#$cid" info "active-cancel:$cid"
              rofi_row copy "Copy Prompt" "" info "active-copy-prompt:$tid"
              rofi_row copy-id "Copy Conversation ID" "#$cid" info "active-copy-id:$cid:$tid"
              rofi_row back "Back" "" info back
            }

            render_chat_submenu() {
              local cid="$1"
              local turn_id="$2"
              local title=""
              if [ -f "$state_file" ]; then
                title=$(jq -r --argjson id "$turn_id" '
                  (.items // [])[] | select((.latest_turn_id // .id // -1) == $id)
                  | (.title // .request_preview // .request // "")
                  | gsub("[[:cntrl:]]+"; " ")
                  | .[0:48]
                ' "$state_file" 2>/dev/null | head -n 1 || true)
              fi

              local id_label="#''${cid}"
              if [ -n "$cid" ] && [ -n "$turn_id" ] && [ "$cid" != "$turn_id" ]; then
                id_label="#''${cid} (turn #''${turn_id})"
              fi

              printf '\000data\037chat-menu:%s:%s\n' "$cid" "$turn_id"
              printf '\000no-custom\037true\n'
              printf '\000keep-selection\037false\n'
              set_placeholder "Conversation action…"
              set_message "Conversation ''${id_label}''${title:+ • $title}"

              rofi_row window "${hcCopy.openInApp}" "" info "chat-open:$turn_id"
              rofi_row compose "Open & Focus Follow-up Composer" "" info "chat-composer:$turn_id"
              rofi_row reply "Quick Reply" "" info "chat-reply:$turn_id"
              rofi_row copy "Copy Answer" "" info "chat-copy-answer:$turn_id"
              rofi_row copy "Copy Prompt" "" info "chat-copy-prompt:$turn_id"
              rofi_row copy-id "Copy Conversation ID" "$id_label" info "chat-copy-id:$cid:$turn_id"
              rofi_row back "Back" "" info back
            }
          ''
          else ''
            render_active_submenu() {
              local cid="$1" tid="$2" about
              mapfile -t about < <(conversation "$tid" '(.icon, .state, .title, .label, .detail)')

              ${helpers.rofiLayout "history-actions"}
              rofi_menu "active-menu:$cid:$tid" false
              rofi_subject "''${about[0]}" "''${about[1]}" "''${about[2]}" "''${about[3]:-Conversation}" "''${about[4]:-Conversation #$cid}"

              rofi_row window "${hcCopy.openLiveInApp}" "" info "active-open:$tid"
              rofi_row reply "Reply" "Queue a follow-up" info "active-reply:$cid"
              rofi_row steer "Steer Now" "Interrupt and redirect" info "active-steer:$cid"
              rofi_row stop "Cancel Conversation" "" info "active-cancel:$cid"
              rofi_row copy "Copy Prompt" "" info "active-copy-prompt:$tid"
              rofi_row copy-id "Copy Conversation ID" "#$cid" info "active-copy-id:$cid:$tid"
              rofi_row back "Back" "" info back
            }

            render_chat_submenu() {
              local cid="$1" turn_id="$2" about turn=""
              mapfile -t about < <(conversation "$turn_id" '(.icon, .title)')
              if [ -n "$cid" ] && [ -n "$turn_id" ] && [ "$cid" != "$turn_id" ]; then
                turn="Turn #$turn_id"
              fi

              ${helpers.rofiLayout "history-actions"}
              rofi_menu "chat-menu:$cid:$turn_id" false
              rofi_subject "''${about[0]}" "" "''${about[1]}" "Conversation #$cid" "$turn"

              rofi_row window "${hcCopy.openInApp}" "" info "chat-open:$turn_id"
              rofi_row compose "Write a Follow-up" "In ${hcCopy.app}" info "chat-composer:$turn_id"
              rofi_row reply "Quick Reply" "" info "chat-reply:$turn_id"
              rofi_row copy "Copy Answer" "" info "chat-copy-answer:$turn_id"
              rofi_row copy "Copy Prompt" "" info "chat-copy-prompt:$turn_id"
              rofi_row copy-id "Copy Conversation ID" "#$cid" info "chat-copy-id:$cid:$turn_id"
              rofi_row back "Back" "" info back
            }
          ''
        }

        retv="''${ROFI_RETV:-0}"
        info="''${ROFI_INFO:-}"

        # Initial invocation
        if [ "$retv" -eq 0 ]; then
          fetch_state
          render_main_menu "false"
          exit 0
        fi

        # Custom keybinds:
        # ROFI_RETV=10 -> kb-custom-1 (Alt+r): Reply via Rofi Ask
        if [ "$retv" -eq 10 ]; then
          case "$info" in
          active:*)
            rest="''${info#active:}"
            cid="''${rest%%:*}"
            launch_ask "$cid"
            exit 0
            ;;
          chat:*)
            rest="''${info#chat:}"
            tid="''${rest#*:}"
            launch_ask "$tid"
            exit 0
            ;;
          *)
            render_main_menu "true"
            exit 0
            ;;
          esac
        fi

        # ROFI_RETV=11 -> kb-custom-2 (Alt+c): Copy answer (chat) or prompt (active thread)
        if [ "$retv" -eq 11 ]; then
          case "$info" in
          chat:*)
            rest="''${info#chat:}"
            turn_id="''${rest#*:}"
            copy_answer_for_id "$turn_id"
            exit 0
            ;;
          active:*)
            rest="''${info#active:}"
            tid="''${rest#*:}"
            copy_prompt_for_id "active" "$tid"
            exit 0
            ;;
          *)
            render_main_menu "true"
            exit 0
            ;;
          esac
        fi

        # ROFI_RETV=12 -> kb-custom-3 (Alt+x): Cancel active thread in place
        if [ "$retv" -eq 12 ]; then
          case "$info" in
          active:*)
            rest="''${info#active:}"
            cid="''${rest%%:*}"
            ${heyComputer} cancel --id "$cid" >/dev/null 2>&1 || true
            wake_watcher
            notify_low "${hcCopy.app}" "Cancelled conversation"
            fetch_state
            render_main_menu "false"
            exit 0
            ;;
          *)
            render_main_menu "true"
            exit 0
            ;;
          esac
        fi

        # ROFI_RETV=13 -> kb-custom-4 (Alt+m): Open Actions Submenu
        if [ "$retv" -eq 13 ]; then
          case "$info" in
          chat:*)
            rest="''${info#chat:}"
            cid="''${rest%%:*}"
            tid="''${rest#*:}"
            render_chat_submenu "$cid" "$tid"
            exit 0
            ;;
          active:*)
            rest="''${info#active:}"
            cid="''${rest%%:*}"
            tid="''${rest#*:}"
            render_active_submenu "$cid" "$tid"
            exit 0
            ;;
          *)
            render_main_menu "true"
            exit 0
            ;;
          esac
        fi

        # ROFI_RETV=14 -> kb-custom-5 (Alt+i): Copy thread/turn ID
        if [ "$retv" -eq 14 ]; then
          case "$info" in
          chat:*)
            rest="''${info#chat:}"
            cid="''${rest%%:*}"
            tid="''${rest#*:}"
            copy_id_for_entry "$cid" "$tid"
            exit 0
            ;;
          active:*)
            rest="''${info#active:}"
            cid="''${rest%%:*}"
            tid="''${rest#*:}"
            copy_id_for_entry "$cid" "$tid"
            exit 0
            ;;
          *)
            render_main_menu "true"
            exit 0
            ;;
          esac
        fi

        # Standard selection (ROFI_RETV == 1)
        case "$info" in
        active:*)
          rest="''${info#active:}"
          tid="''${rest#*:}"
          open_viewer_turn "$tid"
          exit 0
          ;;
        chat:*)
          rest="''${info#chat:}"
          tid="''${rest#*:}"
          open_viewer_turn "$tid"
          exit 0
          ;;
        back)
          render_main_menu "false"
          exit 0
          ;;
        open-ask)
          launch_ask ""
          exit 0
          ;;
        open-schedules)
          launch_rofi_schedules
          exit 0
          ;;
        active-open:*)
          open_viewer_turn "''${info#active-open:}"
          exit 0
          ;;
        active-reply:*)
          launch_ask "''${info#active-reply:}"
          exit 0
          ;;
        active-steer:*)
          launch_steer "''${info#active-steer:}"
          exit 0
          ;;
        active-cancel:*)
          cid="''${info#active-cancel:}"
          ${heyComputer} cancel --id "$cid" >/dev/null 2>&1 || true
          wake_watcher
          notify_low "${hcCopy.app}" "Cancelled conversation"
          fetch_state
          render_main_menu "false"
          exit 0
          ;;
        active-copy-prompt:*)
          copy_prompt_for_id "active" "''${info#active-copy-prompt:}"
          exit 0
          ;;
        active-copy-id:*)
          rest="''${info#active-copy-id:}"
          cid="''${rest%%:*}"
          tid="''${rest#*:}"
          copy_id_for_entry "$cid" "$tid"
          exit 0
          ;;
        chat-open:*)
          open_viewer_turn "''${info#chat-open:}"
          exit 0
          ;;
        chat-composer:*)
          open_viewer_turn "''${info#chat-composer:}" --focus-composer
          exit 0
          ;;
        chat-reply:*)
          launch_ask "''${info#chat-reply:}"
          exit 0
          ;;
        chat-copy-answer:*)
          copy_answer_for_id "''${info#chat-copy-answer:}"
          exit 0
          ;;
        chat-copy-prompt:*)
          copy_prompt_for_id "chat" "''${info#chat-copy-prompt:}"
          exit 0
          ;;
        chat-copy-id:*)
          rest="''${info#chat-copy-id:}"
          cid="''${rest%%:*}"
          tid="''${rest#*:}"
          copy_id_for_entry "$cid" "$tid"
          exit 0
          ;;
        *)
          exit 0
          ;;
        esac
      '';
  };
}
