/*
Rofi `-modi` menu for unified Claude Code & Antigravity CLI coding sessions
(`rofi-launch coding-history`, launched via "Hey Computer Coding").

Pins live, orchestrated, and background sessions at the top followed by historical sessions sorted by recency. Supports `/query`
custom search via `hey-computer coding list --query`.

Keybindings (configured in `rofi-launch.nix`, avoiding `rofi.nix`'s global
`Alt+{h,j,k,l,e,y}` navigation chords):
- `Enter`  : jump into tmux / Ghostty (or `coding takeover` for orchestrated sessions)
- `/query` : type `/<query>` + `Enter` (or unmatched text + `Enter`) to filter via `coding list --query`
- `Alt+c`  : copy resume command (`claude --resume <id>` / `agy --resume <id>`)
- `Alt+m`  : open per-session Actions Submenu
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
  # What is said about a session
  sessionJq = ''
    def repo_base($p):
      ($p // "" | sub("/+$"; "") | split("/") | last // "");
    def session_state:
      if (.is_live // false) | not then "" elif .status == "needs_attention" then "urgent" else "active" end;
    def orchestrated:
      .managed != null and .managed.owner == "orchestrator"
      and .managed.status != "exited" and .managed.status != "failed";
    def session_icon:
      {urgent: "question", active: "working"}[session_state] // (if .cli == "agy" then "antigravity" else "claude" end);
    def session_label:
      if session_state == "urgent" then "${hcCopy.needsInput}"
      elif session_state == "" then ""
      elif orchestrated then "Live, by ${hcCopy.ai}"
      elif .is_background_job then "Live, in the background"
      elif .status == "handed_off" then "Live, you took over"
      else "Live"
      end;
    def session_cli: if .cli == "agy" then "Antigravity" else "Claude" end;
  '';
in {
  rofi-coding-history = helpers.mkScript {
    name = "rofi-coding-history";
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
        state_file="''${XDG_RUNTIME_DIR:-/tmp}/rofi-hc-coding-state.json"

        ${helpers.heyComputerMenu {
          notify = scripts.nixos-notify;
          tag = "hey-computer-coding";
        }}
        ${helpers.rofiRows}

        fetch_state() {
          local query="''${1:-}"
          local raw=""
          local now_ms
          now_ms=$(($(date +%s) * 1000))

          if [ -n "$query" ]; then
            raw=$(${heyComputer} coding list --limit 80 --query "$query" --json 2>/dev/null || true)
          else
            raw=$(${heyComputer} coding list --limit 80 --json 2>/dev/null || true)
          fi

          if [ -n "$raw" ] && printf '%s' "$raw" | jq -e 'type == "array"' >/dev/null 2>&1; then
            local wrapped
            wrapped=$(jq -c --argjson now_ms "$now_ms" --arg q "$query" '{
              now_ms: $now_ms,
              query: (if $q == "" then null else $q end),
              sessions: .
            }' <<<"$raw")
            write_state "$wrapped"
            return 0
          fi

          local empty_json
          empty_json=$(jq -cn --argjson now_ms "$now_ms" --arg q "$query" '{
            now_ms: $now_ms,
            query: (if $q == "" then null else $q end),
            sessions: []
          }')
          write_state "$empty_json"
          return 0
        }

        session_field() {
          local idx="$1"
          local expr="$2"
          if [ -f "$state_file" ] && [[ "$idx" =~ ^[0-9]+$ ]]; then
            jq -r --argjson idx "$idx" "(.sessions[\$idx] // {}) | ($expr)" "$state_file" 2>/dev/null | head -n 1 || true
          fi
        }

        launch_takeover() {
          local hc_id="$1"
          nohup ${pkgs.systemd}/bin/systemd-run --user --scope --quiet --collect -- \
            ${heyComputer} coding takeover "$hc_id" </dev/null >/dev/null 2>&1 &
          wake_watcher
        }

        launch_jump() {
          local idx="$1"
          local cli session_id pane_id cwd bg_id
          cli=$(session_field "$idx" '.cli // ""')
          session_id=$(session_field "$idx" '.session_id // ""')
          pane_id=$(session_field "$idx" '.tmux_pane_id // ""')
          cwd=$(session_field "$idx" '.cwd // ""')
          bg_id=$(session_field "$idx" '.bg_job_id // ""')

          if [ -z "$cli" ] || [ -z "$session_id" ]; then
            notify_low "${hcCopy.codingTitle}" "Session metadata unavailable" "nix-mascot-panicked"
            return 0
          fi

          local args=(coding jump --tool "$cli" --id "$session_id")
          if [ -n "$pane_id" ]; then
            args+=(--pane "$pane_id")
          fi
          if [ -n "$cwd" ]; then
            args+=(--cwd "$cwd")
          fi
          if [ -n "$bg_id" ]; then
            args+=(--bg-id "$bg_id")
          fi

          nohup ${pkgs.systemd}/bin/systemd-run --user --scope --quiet --collect -- \
            ${heyComputer} "''${args[@]}" </dev/null >/dev/null 2>&1 &
        }

        open_or_takeover() {
          local idx="$1"
          local hc_id owner managed_status
          hc_id=$(session_field "$idx" '.managed.id // ""')
          owner=$(session_field "$idx" '.managed.owner // ""')
          managed_status=$(session_field "$idx" '.managed.status // ""')

          if [ -n "$hc_id" ] && [ "$owner" = "orchestrator" ] \
            && [ "$managed_status" != "exited" ] && [ "$managed_status" != "failed" ]; then
            launch_takeover "$hc_id"
          else
            launch_jump "$idx"
          fi
        }

        copy_resume_cmd() {
          local idx="$1"
          local cli session_id cmd
          cli=$(session_field "$idx" '.cli // ""')
          session_id=$(session_field "$idx" '.session_id // ""')
          if [ -z "$cli" ] || [ -z "$session_id" ]; then
            notify_low "${hcCopy.codingTitle}" "No session ID to copy" "nix-mascot-confused"
            return 0
          fi
          cmd="''${cli} --resume ''${session_id}"
          printf '%s' "$cmd" | ${helpers.clipboard.copy}
          notify_low "${hcCopy.codingTitle}" "Copied: ''${cmd}" "nix-mascot-with-clipboard"
        }

        render_main_menu() {
          local keep_sel="''${1:-false}"
          if [ ! -f "$state_file" ]; then
            fetch_state ""
          fi

          local total_count live_count search_query
          total_count=$(jq -r '(.sessions // []) | length' "$state_file" 2>/dev/null || printf '0')
          live_count=$(jq -r '[(.sessions // [])[] | select(.is_live == true)] | length' "$state_file" 2>/dev/null || printf '0')
          search_query=$(jq -r '.query // ""' "$state_file" 2>/dev/null || true)

          ${helpers.rofiLayout "coding"}
          rofi_menu "''${search_query:+search:}''${search_query:-main}" "$keep_sel"
          printf '\000no-custom\037false\n'

          if [ -n "$search_query" ]; then
            if [ "''${#search_query}" -gt 20 ]; then
              printf '\000prompt\037Results for %s…\n' "''${search_query:0:20}"
            else
              printf '\000prompt\037Results for %s\n' "$search_query"
            fi
            rofi_row back "Clear Search" "Back to all coding sessions" info clear-search meta "clear back reset recent"
          elif [ "$live_count" -gt 0 ]; then
            printf '\000prompt\037%s live\n' "$live_count"
          else
            # rofi ignores an empty one
            printf '\000prompt\037 \n'
          fi

          if [ "$total_count" -gt 0 ]; then
            jq -r '
              ${helpers.heyComputerJq}
              ${helpers.rofiRowJq}
              ${sessionJq}

              (.now_ms // (now * 1000)) as $now_ms |
              (.sessions // []) | to_entries[]
              | (.key | tostring) as $idx
              | .value as $s
              | ($s.cli // "claude") as $cli
              | ($s.status // "stopped") as $st
              | ($s.is_live // false) as $live
              | ($s.is_background_job // false) as $bg
              | ($s.managed // null) as $m
              | ($s | orchestrated) as $is_orch
              | (repo_base($s.cwd // "")) as $repo
              | ($s.project_slug // ($m.project_slug // "")) as $proj
              | trunc($s.title // $s.session_id // "(untitled)"; 56) as $title
              | fmt_rel($s.updated_at_ms // 0; $now_ms) as $rel
              | clean([
                  $cli,
                  $st,
                  (if $live then "live running active" else "stopped history" end),
                  (if $is_orch then "orchestrated orch managed" else "" end),
                  (if $bg then "background bg" else "" end),
                  $repo,
                  ($s.cwd // ""),
                  $proj,
                  ($s.title // ""),
                  ($s.session_id // ""),
                  ($m.id // ""),
                  ($s.tmux_session_name // ""),
                  ($s.tmux_window_name // ""),
                  ($s.tmux_pane_id // "")
                ] | join(" ")) as $meta
              | ($s | if session_state == "" then $rel else session_label end) as $label
              | rofi_row(($s | session_icon); $title; ([$label, ($s | session_cli), $repo, (if $proj != $repo then $proj else "" end)] | dots); $meta; "sess:\($idx)")
              | rofi_state($s | session_state)
            ' "$state_file" 2>/dev/null || true
          elif [ -z "$search_query" ]; then
            rofi_row claude "No coding sessions found" "Of Claude Code or Antigravity" info noop
          fi
        }

        render_session_submenu() {
          local idx="$1"
          local about hc_id owner managed_status prev_data
          mapfile -t about < <(jq -r --argjson idx "$idx" '
            ${helpers.heyComputerJq}
            ${helpers.rofiRowJq}
            ${sessionJq}
            (.now_ms // (now * 1000)) as $now_ms
            | .sessions[$idx] // {}
            | session_icon, session_state, trunc(.title // .session_id // ""; 38),
              (if session_state == "" then fmt_rel(.updated_at_ms // 0; $now_ms) else session_label end),
              ([session_cli, repo_base(.cwd)] | dots)
          ' "$state_file" 2>/dev/null || true)
          hc_id=$(session_field "$idx" '.managed.id // ""')
          owner=$(session_field "$idx" '.managed.owner // ""')
          managed_status=$(session_field "$idx" '.managed.status // ""')
          prev_data="''${2:-main}"

          ${helpers.rofiLayout "coding-actions"}
          rofi_menu "menu:$idx:$prev_data" false
          rofi_subject "''${about[0]:-claude}" "''${about[1]:-}" "''${about[2]:-}" "''${about[3]:-}" "''${about[4]:-}"

          rofi_row type "Open in tmux" "" info "act-jump:$idx"
          if [ -n "$hc_id" ] && [ "$managed_status" != "exited" ] && [ "$managed_status" != "failed" ]; then
            if [ "$owner" = "orchestrator" ]; then
              rofi_row continue "${hcCopy.takeover}" "" info "act-takeover:$idx"
            fi
            if [ "$managed_status" = "handed_off" ] || [ "$owner" = "user" ]; then
              rofi_row handback "${hcCopy.handback}" "" info "act-handback:$idx"
            fi
          fi
          rofi_row copy "Copy Resume Command" "" info "act-copy:$idx"
          if [ -n "$hc_id" ] && [ "$managed_status" != "exited" ] && [ "$managed_status" != "failed" ]; then
            rofi_row end "Stop Session" "" info "act-stop:$idx"
          fi
          rofi_row back "Back" "" info back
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

        # Custom input (ROFI_RETV=2): `/query` or unmatched text queries `coding list --query`
        if [ "$retv" -eq 2 ]; then
          typed="''${1:-}"
          query="''${typed#/}"
          query=$(printf '%s' "$query" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
          fetch_state "$query"
          render_main_menu "false"
          exit 0
        fi

        # Custom keybinds (from rofi-launch.nix):
        # ROFI_RETV=10 -> kb-custom-1 (Alt+c): Copy resume command
        if [ "$retv" -eq 10 ]; then
          case "$info" in
          sess:*)
            copy_resume_cmd "''${info#sess:}"
            exit 0
            ;;
          *)
            render_main_menu "true"
            exit 0
            ;;
          esac
        fi

        # ROFI_RETV=11 -> kb-custom-2 (Alt+m): Open per-session Actions Submenu
        if [ "$retv" -eq 11 ]; then
          case "$info" in
          sess:*)
            render_session_submenu "''${info#sess:}" "''${data:-main}"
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
        sess:*)
          open_or_takeover "''${info#sess:}"
          exit 0
          ;;
        clear-search)
          fetch_state ""
          render_main_menu "false"
          exit 0
          ;;
        back)
          prev_search=""
          if [[ "$data" == menu:*:search:* ]]; then
            prev_search="''${data#menu:*:search:}"
          elif [[ "$data" == search:* ]]; then
            prev_search="''${data#search:}"
          fi
          fetch_state "$prev_search"
          render_main_menu "false"
          exit 0
          ;;
        act-jump:*)
          launch_jump "''${info#act-jump:}"
          exit 0
          ;;
        act-takeover:*)
          idx="''${info#act-takeover:}"
          hc_id=$(session_field "$idx" '.managed.id // ""')
          if [ -n "$hc_id" ]; then
            launch_takeover "$hc_id"
          else
            launch_jump "$idx"
          fi
          exit 0
          ;;
        act-handback:*)
          idx="''${info#act-handback:}"
          hc_id=$(session_field "$idx" '.managed.id // ""')
          pane_id=$(session_field "$idx" '.tmux_pane_id // ""')
          if [ -n "$hc_id" ]; then
            hb_args=(coding handback --id "$hc_id")
            if [ -n "$pane_id" ]; then
              hb_args+=(--pane "$pane_id")
            fi
            if ${heyComputer} "''${hb_args[@]}" >/dev/null 2>&1; then
              wake_watcher
              notify_low "${hcCopy.codingTitle}" "Handed back session ''${hc_id}"
            else
              notify_low "${hcCopy.codingTitle}" "Failed to hand back session ''${hc_id}" "nix-mascot-panicked"
            fi
          fi
          fetch_state ""
          render_main_menu "false"
          exit 0
          ;;
        act-copy:*)
          copy_resume_cmd "''${info#act-copy:}"
          exit 0
          ;;
        act-stop:*)
          idx="''${info#act-stop:}"
          hc_id=$(session_field "$idx" '.managed.id // ""')
          if [ -n "$hc_id" ]; then
            if ${heyComputer} coding stop "$hc_id" >/dev/null 2>&1; then
              wake_watcher
              notify_low "${hcCopy.codingTitle}" "Stopped session ''${hc_id}"
            else
              notify_low "${hcCopy.codingTitle}" "Failed to stop session ''${hc_id}" "nix-mascot-panicked"
            fi
          fi
          fetch_state ""
          render_main_menu "false"
          exit 0
          ;;
        *)
          exit 0
          ;;
        esac
      '';
  };
}
