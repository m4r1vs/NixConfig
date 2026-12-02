/*
Rofi `-modi` menu for unified Claude Code & Antigravity CLI coding sessions
(`rofi-launch coding-history`, launched via "Ask Computer Coding History").

Pins live, orchestrated, and background sessions at the top (`● LIVE`, `⚙ ORCH`,
`󰌾 BG`) followed by historical sessions sorted by recency. Supports `/query`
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
  heyComputer = lib.getExe config.home-manager.users.${systemArgs.username}.programs.hey-computer.package;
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

        rasi_escape() {
          printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
        }

        set_placeholder() {
          printf '\000theme\037entry { placeholder: "%s"; }\n' "$(rasi_escape "$1")"
        }

        wake_watcher() {
          pkill -USR1 -f 'waybar-hey-computer watch' 2>/dev/null || true
        }

        notify_low() {
          local summary="$1"
          local body="$2"
          ${scripts.nixos-notify} -u low -e -t 2500 -h string:synchronous:hey-computer-coding "$summary" "$body" || true
        }

        write_state() {
          local payload="$1"
          local tmp
          tmp=$(mktemp "''${state_file}.XXXXXX")
          chmod 600 "$tmp"
          printf '%s\n' "$payload" >"$tmp"
          mv -f "$tmp" "$state_file"
        }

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
            notify_low "Ask Computer Coding" "Session metadata unavailable"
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
            notify_low "Ask Computer Coding" "No session ID to copy"
            return 0
          fi
          cmd="''${cli} --resume ''${session_id}"
          printf '%s' "$cmd" | ${helpers.clipboard.copy}
          notify_low "Ask Computer Coding" "Copied: ''${cmd}"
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

          if [ -n "$search_query" ]; then
            printf '\000data\037search:%s\n' "$search_query"
          else
            printf '\000data\037main\n'
          fi
          printf '\000no-custom\037false\n'
          printf '\000keep-selection\037%s\n' "$keep_sel"

          if [ -n "$search_query" ]; then
            set_placeholder "Coding Search: ''${search_query} (''${total_count} hits) — Enter jump · Alt+c copy · Alt+m menu"
            printf '󰌍  Clear search (back to all coding sessions)\000info\037clear-search\037meta\037clear back reset recent\n'
          elif [ "$live_count" -gt 0 ]; then
            set_placeholder "Coding History (''${live_count} live) — Enter jump · /search · Alt+c copy · Alt+m menu"
          else
            set_placeholder "Coding History — Enter resume · /search · Alt+c copy · Alt+m menu"
          fi

          if [ "$total_count" -gt 0 ]; then
            jq -r '
              def clean($s): ($s // "" | gsub("[[:cntrl:]]+"; " ") | sub("^ +"; "") | sub(" +$"; ""));
              def trunc($s; $n): clean($s) as $t | if ($t | length) > $n then ($t[0:$n] + "…") else $t end;
              def repo_base($p):
                ($p // "" | sub("/+$"; "") | split("/") | last // "");
              def fmt_rel($ts_ms; $now_ms):
                (($now_ms - $ts_ms) / 1000 | floor) as $d |
                if $ts_ms <= 0 then ""
                elif $d < 60 then "just now"
                elif $d < 3600 then "\($d / 60 | floor)m ago"
                elif $d < 86400 then "\($d / 3600 | floor)h ago"
                elif $d < 172800 then "yesterday"
                elif $d < 604800 then "\($d / 86400 | floor)d ago"
                else (($ts_ms / 1000) | floor | strflocaltime("%b %d"))
                end;

              (.now_ms // (now * 1000)) as $now_ms |
              (.sessions // []) | to_entries[]
              | (.key | tostring) as $idx
              | .value as $s
              | ($s.cli // "claude") as $cli
              | (if $cli == "agy" then "󱜙" else "" end) as $cli_icon
              | ($s.status // "stopped") as $st
              | ($s.is_live // false) as $live
              | ($s.is_background_job // false) as $bg
              | ($s.managed // null) as $m
              | (
                  $m != null
                  and ($m.owner // "") == "orchestrator"
                  and ($m.status // "") != "exited"
                  and ($m.status // "") != "failed"
                ) as $is_orch
              | (
                  if $is_orch then
                    if $st == "needs_attention" then "[⚙ ORCH !] "
                    else "[⚙ ORCH] "
                    end
                  elif $bg and $live then
                    "[󰌾 BG] "
                  elif $live then
                    if $st == "needs_attention" then "[● LIVE !] "
                    elif $st == "handed_off" then "[● LIVE · USER] "
                    else "[● LIVE] "
                    end
                  else
                    ""
                  end
                ) as $badge
              | (repo_base($s.cwd // "")) as $repo
              | (if ($repo | length) > 0 then "\($repo) · " else "" end) as $repo_prefix
              | ($s.project_slug // ($m.project_slug // "")) as $proj
              | (if ($proj | length) > 0 then "  [\($proj)]" else "" end) as $proj_badge
              | trunc($s.title // $s.session_id // "(untitled)"; 56) as $title
              | fmt_rel($s.updated_at_ms // 0; $now_ms) as $rel
              | (if ($rel | length) > 0 then "  ·  \($rel)" else "" end) as $age_suffix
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
              | "\($cli_icon)  \($badge)\($repo_prefix)\($title)\($proj_badge)\($age_suffix)\u0000info\u001fsess:\($idx)\u001fmeta\u001f\($meta)"
            ' "$state_file" 2>/dev/null || true
          elif [ -z "$search_query" ]; then
            printf '  No Claude Code or Antigravity sessions found\000info\037noop\n'
          fi
        }

        render_session_submenu() {
          local idx="$1"
          local title cli hc_id owner managed_status prev_data
          title=$(session_field "$idx" '.title // .session_id // "" | gsub("[[:cntrl:]]+"; " ") | .[0:44]')
          cli=$(session_field "$idx" '.cli // ""')
          hc_id=$(session_field "$idx" '.managed.id // ""')
          owner=$(session_field "$idx" '.managed.owner // ""')
          managed_status=$(session_field "$idx" '.managed.status // ""')
          prev_data="''${2:-main}"

          printf '\000data\037menu:%s:%s\n' "$idx" "$prev_data"
          printf '\000no-custom\037true\n'
          printf '\000keep-selection\037false\n'
          set_placeholder "Actions (''${cli}): ''${title}"

          printf '󰌌  Jump / Open in tmux\000info\037act-jump:%s\n' "$idx"
          if [ -n "$hc_id" ] && [ "$managed_status" != "exited" ] && [ "$managed_status" != "failed" ]; then
            if [ "$owner" = "orchestrator" ]; then
              printf '󰁔  Takeover from Computer\000info\037act-takeover:%s\n' "$idx"
            fi
            if [ "$managed_status" = "handed_off" ] || [ "$owner" = "user" ]; then
              printf '󰁍  Handback to Computer\000info\037act-handback:%s\n' "$idx"
            fi
          fi
          printf '󰆏  Copy Resume Command\000info\037act-copy:%s\n' "$idx"
          if [ -n "$hc_id" ] && [ "$managed_status" != "exited" ] && [ "$managed_status" != "failed" ]; then
            printf '󰓛  Stop Session\000info\037act-stop:%s\n' "$idx"
          fi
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
              notify_low "Ask Computer Coding" "Handed back session ''${hc_id}"
            else
              notify_low "Ask Computer Coding" "Failed to hand back session ''${hc_id}"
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
              notify_low "Ask Computer Coding" "Stopped session ''${hc_id}"
            else
              notify_low "Ask Computer Coding" "Failed to stop session ''${hc_id}"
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
