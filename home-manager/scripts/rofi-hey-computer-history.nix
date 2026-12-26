/*
Rofi `-modi` menu for hey-computer conversation history and active threads
(`SUPER + SHIFT + a`, `rofi-launch history`).

Keybindings (configured in `rofi-launch.nix`, avoiding `rofi.nix`'s global
`Alt+{h,j,k,l,e,y}` navigation chords):
- `Enter`  : open thread (live-attached for active threads) in `hey-computer-viewer`
- `/query` : type `/<query>` + `Enter` (or unmatched text + `Enter`) for full-DB FTS5 search
- `Alt+r`  : reply to selected thread/conversation via `rofi-launch ask <id>`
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
  askThemeStr =
    if host.isDarwin
    then ''entry {placeholder:"${hcCopy.askPlaceholder}";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 42;}listview { enabled: false; }''
    else ''entry {placeholder:"${hcCopy.askPlaceholder}";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 42;}'';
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
        ${lib.optionalString host.isDarwin ''
          wake_watcher() {
            ${helpers.menubarSignal 11}
          }
        ''}

        # Fetch history JSON directly from `hey-computer history --json`.
        fetch_state() {
          local query="''${1:-}"
          local raw=""
          local now_ms
          now_ms=$(($(date +%s) * 1000))

          if [ -n "$query" ]; then
            if raw=$(${heyComputer} history --limit 50 --include-failed --json -- "$query" 2>/dev/null) \
              && printf '%s' "$raw" | jq -e 'type == "object" and (.items | type == "array")' >/dev/null 2>&1; then
              write_state "$raw"
              return 0
            fi
          else
            if raw=$(${heyComputer} history --limit 60 --include-failed --json 2>/dev/null) \
              && printf '%s' "$raw" | jq -e 'type == "object" and (.items | type == "array")' >/dev/null 2>&1; then
              write_state "$raw"
              return 0
            fi
          fi

          # Empty state (e.g. history.db not initialized yet)
          local empty_json
          empty_json=$(jq -cn --argjson now_ms "$now_ms" --arg q "$query" '{
            now_ms: $now_ms,
            query: (if $q == "" then null else $q end),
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

        # Invoke rofi directly (not via scripts.rofi-launch) to avoid a Nix derivation cycle with rofi-launch.
        launch_rofi_ask() {
          local reply_id="''${1:-}"
          HEY_COMPUTER_REPLY_TO="$reply_id" \
            HEY_COMPUTER_INTERRUPT="" \
            HEY_COMPUTER_PROMPT_PREFIX="" \
            nohup ${pkgs.rofi}/bin/rofi \
            -modi ask:${scripts.rofi-ask} \
            -show ask \
            -theme-str '${askThemeStr}' \
            </dev/null >/dev/null 2>&1 &
        }

        launch_rofi_ask_steer() {
          local reply_id="''${1:-}"
          HEY_COMPUTER_REPLY_TO="$reply_id" \
            HEY_COMPUTER_INTERRUPT="1" \
            HEY_COMPUTER_PROMPT_PREFIX="Steer #''${reply_id}…" \
            nohup ${pkgs.rofi}/bin/rofi \
            -modi ask:${scripts.rofi-ask} \
            -show ask \
            -theme-str '${askThemeStr}' \
            </dev/null >/dev/null 2>&1 &
        }

        launch_rofi_schedules() {
          ${
          if host.isDarwin
          then ''
            nohup ${heyComputer} view --schedules </dev/null >/dev/null 2>&1 &
          ''
          else ''
            nohup ${pkgs.rofi}/bin/rofi -i \
              -kb-custom-1 "Alt+r" \
              -kb-custom-2 "Alt+p" \
              -kb-custom-3 "Alt+x" \
              -kb-custom-4 "Alt+m" \
              -modi schedules:${scripts.rofi-hey-computer-schedules} \
              -show schedules \
              -theme-str 'entry {placeholder:"${hcCopy.searchSchedulesPlaceholder}";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 42;}mainbox{padding: 24% 22%;}' \
              </dev/null >/dev/null 2>&1 &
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
            fetch_state ""
          fi

          local active_count item_count search_query
          active_count=$(jq -r '(.active_threads // []) | length' "$state_file" 2>/dev/null || printf '0')
          item_count=$(jq -r '(.items // []) | length' "$state_file" 2>/dev/null || printf '0')
          search_query=$(jq -r '.query // ""' "$state_file" 2>/dev/null || true)

          if [ -n "$search_query" ]; then
            printf '\000data\037search:%s\n' "$search_query"
          else
            printf '\000data\037main\n'
          fi
          printf '\000no-custom\037false\n'
          printf '\000keep-selection\037%s\n' "$keep_sel"

          set_placeholder "${hcCopy.searchConversationsPlaceholder}"
          if [ -n "$search_query" ]; then
            ${
          if host.isDarwin
          then ''set_message "Search: ''${search_query} (''${item_count} hits) • Enter open"''
          else ''set_message "Search: ''${search_query} (''${item_count} hits) • Enter open • Alt+r reply • Alt+i ID • Alt+m menu"''
        }
            printf '󰌍  Clear search (back to recent conversations)\000info\037clear-search\037meta\037clear back reset recent chats conversations\n'
          elif [ "$active_count" -gt 0 ]; then
            ${
          if host.isDarwin
          then ''set_message "''${active_count} active • /search • Enter open live"''
          else ''set_message "''${active_count} active • /search • Enter open live • Alt+r reply • Alt+i ID • Alt+x cancel • Alt+m menu"''
        }
          else
            ${
          if host.isDarwin
          then ''set_message "/search • Enter open"''
          else ''set_message "/search • Enter open • Alt+r reply • Alt+c copy • Alt+i ID • Alt+m menu"''
        }
          fi

          # Pinned top section: active & queued threads in daemon order
          if [ -z "$search_query" ] && [ "$active_count" -gt 0 ]; then
            jq -r '
              ${helpers.heyComputerJq}
              def fmt_elapsed($ms):
                ($ms / 1000 | floor) as $s |
                if $s < 0 then "0s"
                elif $s < 60 then "\($s)s"
                elif $s < 3600 then "\($s / 60 | floor)m\($s % 60)s"
                else "\($s / 3600 | floor)h\(($s % 3600) / 60 | floor)m"
                end;

              (.now_ms // (now * 1000)) as $now_ms |
              (.active_threads // [])[]
              | ((.conversation_id // .id) | tostring) as $cid
              | ((.turn_id // .id) | tostring) as $tid
              | (.status // "running") as $st
              | (.profile // "") as $prof
              | (.project_slug // "") as $proj
              | (if ($prof | length) > 0 then " · \($prof)" else "" end) as $prof_tag
              | (if ($proj | length) > 0 then "[\($proj)] " else "" end) as $proj_badge
              | trunc(.title // .request // "(untitled)"; 56) as $title
              | clean(.request // .title // "") as $full_req
              | trunc(.latest_status // ""; 44) as $status_tail
              | trunc(.pending_question.question // ""; 52) as $question_tail
              | (
                  if (.elapsed // "") != "" then .elapsed
                  elif (.elapsed_secs // null) != null then fmt_elapsed(.elapsed_secs * 1000)
                  elif (.started_at_ms // .created_at_ms // null) != null then fmt_elapsed($now_ms - (.started_at_ms // .created_at_ms))
                  else ""
                  end
                ) as $el
              | (if ($el | length) > 0 then " \($el)" else "" end) as $el_tag
              | clean("active conversation thread \($st) needs input \($prof) \($proj) #\($cid) #\($tid) \($full_req) \($status_tail) \($question_tail)") as $meta
              | if $st == "needs_attention" then
                  "󱚠  [${hcCopy.needsInputBadge}…\($el_tag)\($prof_tag)] \($proj_badge)#\($cid): \($title)\(if ($question_tail | length) > 0 then "  —  \($question_tail)" else "" end)\u0000info\u001factive:\($cid):\($tid)\u001fmeta\u001f\($meta)"
                elif $st == "queued" then
                  "󰔟  [queued…\($prof_tag)] \($proj_badge)#\($cid): \($title)\u0000info\u001factive:\($cid):\($tid)\u001fmeta\u001f\($meta)"
                else
                  "󱚣  [running…\($el_tag)\($prof_tag)] \($proj_badge)#\($cid): \($title)\(if ($status_tail | length) > 0 then "  —  \($status_tail)" else "" end)\u0000info\u001factive:\($cid):\($tid)\u001fmeta\u001f\($meta)"
                end
            ' "$state_file" 2>/dev/null || true
          fi

          # Chronological thread-grouped past chats
          if [ "$item_count" -gt 0 ]; then
            jq -r '
              ${helpers.heyComputerJq}
              ${helpers.heyComputerScheduleJq}

              (.now_ms // (now * 1000)) as $now_ms |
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
                  if (.relative_time // "") != "" then .relative_time
                  else fmt_rel($ts; $now_ms)
                  end
                ) as $rel
              | (
                  if (.local_date // "") != "" then .local_date
                  elif (.date // "") != "" then .date
                  elif $ts > 0 then (($ts / 1000) | floor | strflocaltime("%Y-%m-%d"))
                  else ""
                  end
                ) as $date
              | (
                  if $status == "failed" or $status == "cancelled" then "󰅚"
                  elif schedule_icon($sched) != null then schedule_icon($sched)
                  elif $origin == "distill" then "󰧑"
                  elif $origin == "schedule" or $origin == "schedule_script" or ($sched | length) > 0 then "󰔟"
                  elif $origin == "voice" then "󰍬"
                  else "󰌌"
                  end
                ) as $icon
              | trunc(.title // .request_preview // .request // "(untitled)"; 52) as $title
              | clean(.answer_preview // .snippet // "") as $raw_prev
              | trunc($raw_prev; 58) as $prev
              | trunc(.error_message // ""; 48) as $err
              | (.turn_count // 1) as $turns
              | (.widget_count // 0) as $widgets
              | (if $turns > 1 then "  💬 \($turns)" else "" end) as $turn_badge
              | (
                  if $status == "failed" or $status == "cancelled" then
                    if ($err | length) > 0 then "  —  [\($status)] \($err)"
                    else "  —  [\($status)]"
                    end
                  elif ($prev | length) > 0 then
                    "  —  \($prev)"
                  elif $widgets > 0 then
                    "  —  [\($widgets) widget\(if $widgets == 1 then "" else "s" end)]"
                  else
                    ""
                  end
                ) as $tail
              | (if ($rel | length) > 0 then "\($rel) · " else "" end) as $time_prefix
              | clean("#\($cid) #\($tid) \($origin) \($lane) \($prof) \($status) \($sched) \($proj) \($date) \(.title // .request // "") \($raw_prev)") as $meta
              | "\($icon)  \($time_prefix)\($proj_badge)\($title)\($tail)\($turn_badge)\u0000info\u001fchat:\($cid):\($tid)\u001fmeta\u001f\($meta)"
            ' "$state_file" 2>/dev/null || true
          elif [ "$active_count" -eq 0 ] && [ -z "$search_query" ]; then
            printf '󰚩  ${hcCopy.askPlaceholder}  (no conversations yet)\000info\037open-ask\n'
            printf '󰔟  ${hcCopy.schedules}…\000info\037open-schedules\n'
          fi
        }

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

          printf '󰕮  ${hcCopy.openLiveInApp}\000info\037active-open:%s\n' "$tid"
          printf '󰑚  Reply (Queue Follow-up)\000info\037active-reply:%s\n' "$cid"
          printf '󱓞  Steer Now (Interrupt & Redirect)\000info\037active-steer:%s\n' "$cid"
          printf '󰜺  Cancel Conversation #%s\000info\037active-cancel:%s\n' "$cid" "$cid"
          printf '󰆏  Copy Prompt\000info\037active-copy-prompt:%s\n' "$tid"
          printf '󰌷  Copy Conversation ID\000info\037active-copy-id:%s:%s\n' "$cid" "$tid"
          printf '󰌍  Back\000info\037back\n'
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

          printf '󰕮  ${hcCopy.openInApp}\000info\037chat-open:%s\n' "$turn_id"
          printf '󰏫  Open & Focus Follow-up Composer\000info\037chat-composer:%s\n' "$turn_id"
          printf '󰑚  Quick Reply\000info\037chat-reply:%s\n' "$turn_id"
          printf '󰆏  Copy Answer\000info\037chat-copy-answer:%s\n' "$turn_id"
          printf '󰅍  Copy Prompt\000info\037chat-copy-prompt:%s\n' "$turn_id"
          printf '󰌷  Copy Conversation ID (%s)\000info\037chat-copy-id:%s:%s\n' "$id_label" "$cid" "$turn_id"
          printf '󰌍  Back\000info\037back\n'
        }

        retv="''${ROFI_RETV:-0}"
        info="''${ROFI_INFO:-}"
        data="''${ROFI_DATA:-}"

        # Initial invocation
        if [ "$retv" -eq 0 ]; then
          fetch_state ""
          render_main_menu "false"
          exit 0
        fi

        # Custom input (ROFI_RETV=2): `/query` or unmatched text runs full-DB FTS5 search
        if [ "$retv" -eq 2 ]; then
          typed="''${1:-}"
          query="''${typed#/}"
          query=$(printf '%s' "$query" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
          fetch_state "$query"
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
            launch_rofi_ask "$cid"
            exit 0
            ;;
          chat:*)
            rest="''${info#chat:}"
            tid="''${rest#*:}"
            launch_rofi_ask "$tid"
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
            fetch_state ""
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
        clear-search)
          fetch_state ""
          render_main_menu "false"
          exit 0
          ;;
        back)
          if [[ "$data" == search:* ]]; then
            fetch_state "''${data#search:}"
          fi
          render_main_menu "false"
          exit 0
          ;;
        open-ask)
          launch_rofi_ask ""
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
          launch_rofi_ask "''${info#active-reply:}"
          exit 0
          ;;
        active-steer:*)
          launch_rofi_ask_steer "''${info#active-steer:}"
          exit 0
          ;;
        active-cancel:*)
          cid="''${info#active-cancel:}"
          ${heyComputer} cancel --id "$cid" >/dev/null 2>&1 || true
          wake_watcher
          notify_low "${hcCopy.app}" "Cancelled conversation"
          fetch_state ""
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
          launch_rofi_ask "''${info#chat-reply:}"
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
