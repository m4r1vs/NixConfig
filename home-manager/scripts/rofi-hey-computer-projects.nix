/*
Rofi `-modi` menu for hey-computer dual-store projects (`rofi-launch projects`,
launched via the "Ask Computer Projects" desktop entry).

Default view shows `planning` and `active` projects (`pinned` first, then
`active`, then `planning`). Press `Alt+a` (or select the toggle row) to include
`done` and `archived` projects.

Keybindings (configured in `rofi-launch.nix`, avoiding `rofi.nix`'s global
`Alt+{h,j,k,l,e,y}` navigation chords):
- `Enter` : open Project Workspace in `hey-computer-viewer`
- `Alt+r` : launch pre-scoped `rofi-ask` (`HEY_COMPUTER_PROJECT=<slug>`)
- `Alt+o` : open project's main Obsidian hub note
- `Alt+p` : toggle pin (`hey-computer projects set <slug> --pin toggle`) in place
- `Alt+a` : toggle Active & Planning vs All statuses in place
- `Alt+m` : open per-project Actions Submenu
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
  vaultName = systemArgs.obsidianVault or "Obsidian Vault";
in {
  rofi-hey-computer-projects = helpers.mkScript {
    name = "rofi-hey-computer-projects";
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
        state_file="''${XDG_RUNTIME_DIR:-/tmp}/rofi-hc-projects-state.json"
        vault_name=${lib.escapeShellArg vaultName}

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
          ${scripts.nixos-notify} -u low -e -t 2500 -h string:synchronous:hey-computer-projects "$summary" "$body" || true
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
          local raw=""
          if raw=$(${heyComputer} projects list --all --json 2>/dev/null) \
            && printf '%s' "$raw" | jq -e 'type == "array"' >/dev/null 2>&1; then
            write_state "$raw"
            return 0
          fi
          write_state "[]"
          return 0
        }

        project_field() {
          local slug="$1"
          local expr="$2"
          if [ -f "$state_file" ]; then
            jq -r --arg slug "$slug" ".[] | select(.slug == \$slug) | ($expr)" "$state_file" 2>/dev/null | head -n 1 || true
          fi
        }

        open_viewer_project() {
          local slug="$1"
          nohup ${pkgs.systemd}/bin/systemd-run --user --scope --quiet --collect -- \
            ${heyComputer} view --project "$slug" </dev/null >/dev/null 2>&1 &
        }

        # Invoke rofi directly (not via scripts.rofi-launch) to avoid a Nix derivation cycle with rofi-launch.
        launch_rofi_ask_project() {
          local slug="$1"
          local escaped_slug
          escaped_slug=$(rasi_escape "$slug")
          nohup ${pkgs.systemd}/bin/systemd-run --user --scope --quiet --collect -- \
            env HEY_COMPUTER_PROJECT="$slug" ${pkgs.rofi}/bin/rofi \
            -modi ask:${scripts.rofi-ask} \
            -show ask \
            -theme-str "entry {placeholder:\"Ask Computer [''${escaped_slug}]...\";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 42;}" \
            </dev/null >/dev/null 2>&1 &
        }

        open_obsidian_note() {
          local slug="$1"
          local rel_path title encoded_vault encoded_note
          rel_path=$(project_field "$slug" '.hub_rel_path // ""')
          title=$(project_field "$slug" '.title // .slug // ""')
          if [ -z "$rel_path" ]; then
            notify_low "Ask Computer Projects" "No Obsidian note found for ''${slug}"
            return 0
          fi
          encoded_vault=$(jq -rn --arg v "$vault_name" '$v | @uri')
          encoded_note=$(jq -rn --arg f "$rel_path" '$f | sub("\\.md$"; "") | @uri | gsub("%2F"; "/")')
          nohup ${pkgs.systemd}/bin/systemd-run --user --scope --quiet --collect -- \
            ${helpers.openUrl} "obsidian://open?vault=''${encoded_vault}&file=''${encoded_note}" </dev/null >/dev/null 2>&1 &
          notify_low "Ask Computer Projects" "Opened in Obsidian: ''${title:-$slug}"
        }

        render_main_menu() {
          local view="''${1:-active}"
          local keep_sel="''${2:-false}"

          if [ ! -f "$state_file" ]; then
            fetch_state
          fi

          local total_count active_count hidden_count
          total_count=$(jq -r 'length' "$state_file" 2>/dev/null || printf '0')
          active_count=$(jq -r '[.[] | select(.status == "active" or .status == "planning")] | length' "$state_file" 2>/dev/null || printf '0')
          hidden_count=$((total_count - active_count))

          printf '\000data\037view:%s\n' "$view"
          printf '\000no-custom\037true\n'
          printf '\000keep-selection\037%s\n' "$keep_sel"

          if [ "$view" = "all" ]; then
            set_placeholder "Projects (all ''${total_count}) — Enter view · Alt+r ask · Alt+o note · Alt+p pin · Alt+a filter · Alt+m menu"
          else
            set_placeholder "Projects (''${active_count} active/planning) — Enter view · Alt+r ask · Alt+o note · Alt+p pin · Alt+a all · Alt+m menu"
          fi

          jq -r --arg view "$view" '
            def clean($s): ($s // "" | gsub("[[:cntrl:]]+"; " ") | sub("^ +"; "") | sub(" +$"; ""));
            def trunc($s; $n): clean($s) as $t | if ($t | length) > $n then ($t[0:$n] + "…") else $t end;
            def status_rank($s):
              if $s == "active" then 0
              elif $s == "planning" then 1
              elif $s == "done" then 2
              else 3
              end;
            def path_base($p):
              ($p // "" | sub("/+$"; "") | split("/") | last // "");
            def repo_label($r):
              ($r // "" | sub("^https?://[^/]+/"; "") | sub("\\.git$"; ""));

            [ .[] | select($view == "all" or .status == "active" or .status == "planning") ]
            | sort_by([(if (.pinned // false) then 0 else 1 end), status_rank(.status // "active"), ((.title // .slug // "") | ascii_downcase)])
            | .[]
            | (.slug // "") as $slug
            | (.status // "active") as $st
            | (.pinned // false) as $pinned
            | trunc(.title // $slug; 48) as $title
            | (
                if $st == "active" then "●"
                elif $st == "planning" then "◐"
                elif $st == "done" then "󰄬"
                else "󰀼"
                end
              ) as $icon
            | (if $pinned then " " else "" end) as $pin_glyph
            | (
                if ((.repos // []) | length) > 0 then
                  "  ·  󰳏 " + repo_label(.repos[0])
                elif ((.paths // []) | length) > 0 then
                  "  ·  󰉋 " + path_base(.paths[0])
                elif ((.tags // []) | length) > 0 then
                  "  ·  #" + ((.tags[0:2]) | join(" #"))
                else
                  ""
                end
              ) as $hint
            | clean([
                $slug,
                $st,
                (if $pinned then "pinned" else "" end),
                (.title // ""),
                ((.tags // []) | join(" ")),
                ((.repos // []) | join(" ")),
                ((.paths // []) | join(" ")),
                ((.aliases // []) | join(" ")),
                ((.linear_project // []) | join(" ")),
                ((.agent.routing_tags // []) | join(" ")),
                (.agent.preferred_cli // "")
              ] | join(" ")) as $meta
            | "\($icon)  \($pin_glyph)\($title)  [\($st)]\($hint)\u0000info\u001fproject:\($slug)\u001fmeta\u001f\($meta)"
          ' "$state_file" 2>/dev/null || true

          if [ "$total_count" -eq 0 ]; then
            printf '󰉋  No projects found in Obsidian vault (add type: project frontmatter)\000info\037noop\n'
          elif [ "$view" = "all" ]; then
            printf '󰈉  Show Active & Planning only  [Alt+a]\000info\037toggle-all\037meta\037filter active planning hide done archived toggle\n'
          elif [ "$hidden_count" -gt 0 ]; then
            printf '󰈈  Show all statuses (%s done/archived hidden)  [Alt+a]\000info\037toggle-all\037meta\037all done archived show toggle\n' "$hidden_count"
          fi
        }

        render_project_submenu() {
          local slug="$1"
          local view="''${2:-active}"
          local title status pinned pin_label

          title=$(project_field "$slug" '.title // .slug // ""')
          status=$(project_field "$slug" '.status // "active"')
          pinned=$(project_field "$slug" 'if (.pinned // false) then "true" else "false" end')

          if [ "$pinned" = "true" ]; then
            pin_label="Unpin Project"
          else
            pin_label="Pin Project"
          fi

          printf '\000data\037menu:%s:%s\n' "$view" "$slug"
          printf '\000no-custom\037true\n'
          printf '\000keep-selection\037false\n'
          set_placeholder "Actions for ''${title:-$slug} [''${status}]"

          printf '󰕮  Open in Viewer\000info\037act-view:%s\n' "$slug"
          printf '󰚩  Ask Computer in Project\000info\037act-ask:%s\n' "$slug"
          printf '󰠮  Open Obsidian Note\000info\037act-obsidian:%s\n' "$slug"
          printf '  %s\000info\037act-pin:%s\n' "$pin_label" "$slug"
          if [ "$status" != "planning" ]; then
            printf '◐  Set Status: Planning\000info\037act-status:planning:%s\n' "$slug"
          fi
          if [ "$status" != "active" ]; then
            printf '●  Set Status: Active\000info\037act-status:active:%s\n' "$slug"
          fi
          if [ "$status" != "done" ]; then
            printf '󰄬  Set Status: Done\000info\037act-status:done:%s\n' "$slug"
          fi
          if [ "$status" != "archived" ]; then
            printf '󰀼  Set Status: Archived\000info\037act-status:archived:%s\n' "$slug"
          fi
          printf '󰌍  Back\000info\037back\n'
        }

        retv="''${ROFI_RETV:-0}"
        info="''${ROFI_INFO:-}"
        data="''${ROFI_DATA:-}"

        current_view="active"
        case "$data" in
        view:all | menu:all:*)
          current_view="all"
          ;;
        esac

        # Initial invocation
        if [ "$retv" -eq 0 ]; then
          fetch_state
          render_main_menu "active" "false"
          exit 0
        fi

        # Custom keybinds (from rofi-launch.nix):
        # ROFI_RETV=10 -> kb-custom-1 (Alt+r): Ask Computer in project scope
        if [ "$retv" -eq 10 ]; then
          case "$info" in
          project:*)
            launch_rofi_ask_project "''${info#project:}"
            exit 0
            ;;
          *)
            render_main_menu "$current_view" "true"
            exit 0
            ;;
          esac
        fi

        # ROFI_RETV=11 -> kb-custom-2 (Alt+o): Open Obsidian hub note
        if [ "$retv" -eq 11 ]; then
          case "$info" in
          project:*)
            open_obsidian_note "''${info#project:}"
            exit 0
            ;;
          *)
            render_main_menu "$current_view" "true"
            exit 0
            ;;
          esac
        fi

        # ROFI_RETV=12 -> kb-custom-3 (Alt+p): Toggle pin in place
        if [ "$retv" -eq 12 ]; then
          case "$info" in
          project:*)
            slug="''${info#project:}"
            if ${heyComputer} projects set "$slug" --pin toggle >/dev/null 2>&1; then
              wake_watcher
              fetch_state
              pinned_now=$(project_field "$slug" 'if (.pinned // false) then "Pinned" else "Unpinned" end')
              notify_low "Ask Computer Projects" "''${pinned_now}: ''${slug}"
            else
              notify_low "Ask Computer Projects" "Failed to toggle pin for ''${slug}"
            fi
            render_main_menu "$current_view" "true"
            exit 0
            ;;
          *)
            render_main_menu "$current_view" "true"
            exit 0
            ;;
          esac
        fi

        # ROFI_RETV=13 -> kb-custom-4 (Alt+a): Toggle active+planning vs all statuses in place
        if [ "$retv" -eq 13 ]; then
          if [ "$current_view" = "all" ]; then
            render_main_menu "active" "false"
          else
            render_main_menu "all" "false"
          fi
          exit 0
        fi

        # ROFI_RETV=14 -> kb-custom-5 (Alt+m): Open per-project Actions Submenu
        if [ "$retv" -eq 14 ]; then
          case "$info" in
          project:*)
            render_project_submenu "''${info#project:}" "$current_view"
            exit 0
            ;;
          *)
            render_main_menu "$current_view" "true"
            exit 0
            ;;
          esac
        fi

        # Standard selection (ROFI_RETV == 1)
        case "$info" in
        project:*)
          open_viewer_project "''${info#project:}"
          exit 0
          ;;
        toggle-all)
          if [ "$current_view" = "all" ]; then
            render_main_menu "active" "false"
          else
            render_main_menu "all" "false"
          fi
          exit 0
          ;;
        back)
          render_main_menu "$current_view" "false"
          exit 0
          ;;
        act-view:*)
          open_viewer_project "''${info#act-view:}"
          exit 0
          ;;
        act-ask:*)
          launch_rofi_ask_project "''${info#act-ask:}"
          exit 0
          ;;
        act-obsidian:*)
          open_obsidian_note "''${info#act-obsidian:}"
          exit 0
          ;;
        act-pin:*)
          slug="''${info#act-pin:}"
          if ${heyComputer} projects set "$slug" --pin toggle >/dev/null 2>&1; then
            wake_watcher
            fetch_state
            pinned_now=$(project_field "$slug" 'if (.pinned // false) then "Pinned" else "Unpinned" end')
            notify_low "Ask Computer Projects" "''${pinned_now}: ''${slug}"
          else
            notify_low "Ask Computer Projects" "Failed to toggle pin for ''${slug}"
          fi
          render_main_menu "$current_view" "false"
          exit 0
          ;;
        act-status:*)
          rest="''${info#act-status:}"
          new_status="''${rest%%:*}"
          slug="''${rest#*:}"
          if ${heyComputer} projects set "$slug" --status "$new_status" >/dev/null 2>&1; then
            wake_watcher
            fetch_state
            notify_low "Ask Computer Projects" "Set ''${slug} → ''${new_status}"
          else
            notify_low "Ask Computer Projects" "Failed to set status for ''${slug}"
          fi
          render_main_menu "$current_view" "false"
          exit 0
          ;;
        *)
          exit 0
          ;;
        esac
      '';
  };
}
