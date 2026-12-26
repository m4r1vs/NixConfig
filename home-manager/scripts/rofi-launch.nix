{
  pkgs,
  scripts,
  helpers,
  host,
  lib,
  config,
  systemArgs,
  ...
}: let
  hcCopy = helpers.heyComputerCopy;
  hmCfg = config.home-manager.users.${systemArgs.username};
  hasHeyComputer = hmCfg.programs.configured.hey-computer.enable or false;
  hasHeyComputerLinux = (!host.isDarwin) && hasHeyComputer;
  hasHeyComputerDarwin = host.isDarwin && hasHeyComputer;
  inherit (helpers) heyComputerViewer;
  hasAirdrop =
    (!host.isDarwin)
    && (hmCfg.programs.configured.airdrop.enable or false);
  hasRemarkable =
    hmCfg.programs.configured.remarkable.enable or false;
  hasBrowserIntegration =
    hmCfg.programs.configured.browser-integration.enable or false;
  # On macOS. Join with newlines: rofi's .rasi lexer matches double-quoted strings greedily
  # on a single line, so two quoted strings on one line swallow everything between them.
  emojiThemeStr = lib.concatStringsSep "\n" [
    ''window { fullscreen: true; padding: 0px; orientation: vertical; children: [ dummy-top, center-row, dummy-bottom ]; }''
    ''dummy-top, dummy-bottom, dummy-left, dummy-right { expand: true; background-color: transparent; }''
    ''center-row { orientation: horizontal; expand: false; background-color: transparent; children: [ dummy-left, mainbox, dummy-right ]; }''
    ''mainbox { expand: false; width: 680px; padding: 0px; children: [ inputbar, listview ]; }''
    ''inputbar { padding: 10px 14px; margin: 0px; children: [ entry ]; }''
    ''entry { padding: 0px; margin: 0px; }''
    ''icon-current-entry { enabled: false; }''
    ''listview { dynamic: false; columns: 10; lines: 7; layout: vertical; flow: horizontal; reverse: false; fixed-columns: true; fixed-lines: true; spacing: 4px; padding: 8px 10px 10px 10px; border: 0px; }''
    ''element { orientation: vertical; padding: 6px; margin: 0px; }''
    ''element-icon { enabled: false; }''
    ''element-text { enabled: true; font: "Apple Color Emoji 26"; horizontal-align: 0.5; vertical-align: 0.5; padding: 0px; margin: 0px; }''
  ];
  # rofi draws the icons of menu rows as part of the text (helpers.rofiRows)
  rowIcons = lib.optionalString (!host.isDarwin) "element-icon{enabled:false;}icon-current-entry{enabled:false;}";
  # On Linux, a script mode opens its own view (helpers.rofiLayout)
  darwinTheme = theme: lib.optionalString host.isDarwin " -theme-str ${lib.escapeShellArg theme}";
  search =
    if host.isDarwin
    then ''${pkgs.rofi}/bin/rofi -theme-str "entry {placeholder: \"Launch a Program...\";padding: 10 10 0 4;}" -combi-modi search:${scripts.rofi-search},drun -show combi -drun-display-format "{name} [<span weight='regular' size='small'> {generic}</span>]"''
    else ''
      ${helpers.rofiView "launcher"}
      ${pkgs.rofi}/bin/rofi "''${rofi_view[@]}" -combi-modi search:${scripts.rofi-search},drun -show combi -eh 2 \
        -combi-display-format "{text}" \
        -drun-display-format "{name}[&#10;<span size='12pt' weight='regular' alpha='75%'>{generic}</span>]"
    '';
  emojiArgs =
    if host.isDarwin
    then "emoji_args=${lib.escapeShellArg "-theme-str '${emojiThemeStr}'"}"
    else ''
      ${helpers.rofiView "emoji"}
      emoji_args="''${rofi_view[*]@Q}"
    '';
in {
  rofi-launch = helpers.mkScript {
    name = "rofi-launch";
    text =
      # bash
      ''
        export PATH="${pkgs.rofi}/bin:/usr/bin:$PATH"
        case "''${1:-}" in
          ssh)
            exec ${scripts.rofi-ssh}
            ;;
          search)
            ${search}
            ;;
          emoji)
            # Use --action print on both Darwin and Linux instead of rofimoji's
            # --action clipboard: upstream WTypeTyper hits wtype's keycode-1/Escape
            # keymap-restore race in GTK3/Gecko (Zen), and WlClipboarder restores
            # the old clipboard 0 ms after typing, cancelling the wl_data_offer
            # before async Wayland pastes read it. Leaving the picked emoji on the
            # clipboard matches Darwin and rofi-cliphist (previous entry stays in
            # cliphist history).
            ${emojiArgs}
            picked=$(${pkgs.rofimoji}/bin/rofimoji \
              --selector-args="$emoji_args" \
              --hidden-descriptions \
              --action print \
              --prompt "" \
              --skin-tone neutral \
              --selector rofi \
              --max-recent 0 || true)
            if [ -n "$picked" ]; then
              printf '%s' "$picked" | ${helpers.clipboard.copy} >/dev/null 2>&1
              ${scripts.paste-string} || true
            fi
            ;;
          calc)
            ${pkgs.rofi}/bin/rofi -modi calculator:${scripts.rofi-calculator} -show calculator -theme-str "entry {placeholder:\"Ask a Question...\";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 42;}"
            ;;
          wallpaper)
            ${scripts.rofi-wallpaper}
            ;;
          power)
            ${pkgs.rofi}/bin/rofi -show power-menu -modi power-menu:${scripts.rofi-power-menu}${darwinTheme "entry {placeholder:\"Power Menu...\";}inputbar{padding: 0 0 0 42;}mainbox{padding: 38% 44%;}"}
            ;;
          cliphist)
            ${
          if host.isDarwin
          then ''${pkgs.rofi}/bin/rofi -show cliphist -i -theme-str "entry {placeholder:\"Search your Clipboard...\";}"''
          else "${scripts.rofi-cliphist}"
        }
            ;;
          lights)
            ${pkgs.rofi}/bin/rofi -modi lights:${scripts.rofi-lights} -show lights${lib.optionalString (!host.isDarwin) " -scroll-method 1"}${darwinTheme "entry {placeholder:\"Select a room...\";}inputbar{padding: 0 0 0 50;}mainbox{padding: 32% 36%;}"}
            ;;
          ${lib.optionalString host.isDarwin ''
          menubar)
            ${pkgs.rofi}/bin/rofi -show menubar -i -theme-str "entry {placeholder:\"Search Menu Bar...\";}"
            ;;
        ''}
          ${lib.optionalString (!host.isDarwin) ''
          bluetooth)
            ${pkgs.rofi}/bin/rofi -modi bluetooth:${scripts.rofi-bluetooth} -show bluetooth -scroll-method 1
            ;;
          buds)
            ${scripts.rofi-galaxy-buds}
            ;;
          powermode)
            ${scripts.rofi-powermode}
            ;;
          nightlight)
            ${scripts.rofi-nightlight}
            ;;
          wifi)
            ${scripts.rofi-wifi}
            ;;
        ''}
          ${lib.optionalString hasAirdrop ''
          airdrop)
            ${scripts.rofi-airdrop}
            ;;
        ''}
          ${lib.optionalString hasRemarkable ''
          remarkable)
            ${scripts.rofi-remarkable}
            ;;
        ''}
          ${lib.optionalString hasHeyComputerLinux ''
          ask)
            reply_to="''${2:-''${HEY_COMPUTER_REPLY_TO:-}}"
            yazi_tmp=""
            cleanup_yazi_tmp() {
              [ -z "''${yazi_tmp:-}" ] || ${pkgs.coreutils}/bin/rm -rf -- "$yazi_tmp"
            }
            trap cleanup_yazi_tmp EXIT

            if [ -z "$reply_to" ] && [ -z "''${HEY_COMPUTER_ATTACH_FILE:-}" ] && [ -z "''${HEY_COMPUTER_ATTACH_IMAGE:-}" ]; then
              reg_dir="''${XDG_RUNTIME_DIR:-/tmp}/hey-computer-yazi"
              live_pids=()
              live_yids=()
              if [ -d "$reg_dir" ]; then
                for reg_file in "$reg_dir"/*; do
                  [ -f "$reg_file" ] || continue
                  ypid="''${reg_file##*/}"
                  if [[ "$ypid" =~ ^[0-9]+$ ]] && [ "$(${pkgs.coreutils}/bin/cat "/proc/$ypid/comm" 2>/dev/null || true)" = "yazi" ]; then
                    yid=$(${pkgs.coreutils}/bin/cat -- "$reg_file" 2>/dev/null || true)
                    if [ -n "$yid" ]; then
                      live_pids+=("$ypid")
                      live_yids+=("$yid")
                    fi
                  else
                    ${pkgs.coreutils}/bin/rm -f -- "$reg_file"
                  fi
                done
              fi

              if [ "''${#live_pids[@]}" -gt 0 ]; then
                is_descendant_of() {
                  local cur="$1" target="$2" depth=0 ppid=""
                  while [ -n "$cur" ] && [ "$cur" -gt 1 ] && [ "$depth" -lt 16 ]; do
                    if [ "$cur" = "$target" ]; then
                      return 0
                    fi
                    ppid=$(${pkgs.gnused}/bin/sed -n 's/^PPid:[[:space:]]*//p' "/proc/$cur/status" 2>/dev/null || true)
                    if [ -z "$ppid" ] || [ "$ppid" = "$cur" ]; then
                      break
                    fi
                    cur="$ppid"
                    depth=$((depth + 1))
                  done
                  return 1
                }

                monitors_json=$(${pkgs.hyprland}/bin/hyprctl monitors -j 2>/dev/null || true)
                clients_json=$(${pkgs.hyprland}/bin/hyprctl clients -j 2>/dev/null || true)
                ws_pids=()
                if [ -n "$monitors_json" ] && [ -n "$clients_json" ]; then
                  mapfile -t ws_pids < <(${pkgs.jq}/bin/jq -r --argjson mons "$monitors_json" '
                    (($mons | map(select(.focused == true))) + $mons)[0] as $m
                    | [
                        ($m.activeWorkspace.id // empty),
                        (if (($m.specialWorkspace.id // 0) != 0 and ($m.specialWorkspace.name // "") != "special:hey_computer")
                         then $m.specialWorkspace.id else empty end)
                      ] as $ws_ids
                    | [ .[] | select(.mapped == true and .hidden == false and (.pid // 0) > 0 and (.workspace.id as $w | ($ws_ids | index($w)) != null)) ]
                    | sort_by(.focusHistoryID)
                    | .[].pid
                  ' <<<"$clients_json" 2>/dev/null || true)
                fi

                tmux_clients=()
                tmux_panes=()
                if [ "''${#ws_pids[@]}" -gt 0 ]; then
                  mapfile -t tmux_clients < <(${pkgs.tmux}/bin/tmux list-clients -F '#{client_pid} #{window_id}' 2>/dev/null || true)
                  if [ "''${#tmux_clients[@]}" -gt 0 ]; then
                    mapfile -t tmux_panes < <(${pkgs.tmux}/bin/tmux list-panes -a -F '#{window_id} #{pane_active} #{pane_pid}' 2>/dev/null || true)
                  fi
                fi

                matched_yid=""
                for ws_pid in "''${ws_pids[@]}"; do
                  for i in "''${!live_pids[@]}"; do
                    if is_descendant_of "''${live_pids[$i]}" "$ws_pid"; then
                      matched_yid="''${live_yids[$i]}"
                      break 2
                    fi
                  done

                  for tc in "''${tmux_clients[@]}"; do
                    read -r tc_pid tc_win <<<"$tc" || true
                    if [ -n "''${tc_pid:-}" ] && is_descendant_of "$tc_pid" "$ws_pid"; then
                      for active_want in 1 0; do
                        for tp in "''${tmux_panes[@]}"; do
                          read -r tp_win tp_act tp_pid <<<"$tp" || true
                          if [ "''${tp_win:-}" = "''${tc_win:-}" ] && [ "''${tp_act:-}" = "$active_want" ] && [ -n "''${tp_pid:-}" ]; then
                            for i in "''${!live_pids[@]}"; do
                              if is_descendant_of "''${live_pids[$i]}" "$tp_pid"; then
                                matched_yid="''${live_yids[$i]}"
                                break 4
                              fi
                            done
                          fi
                        done
                      done
                    fi
                  done
                done

                # Without a temporary directory there is no fifo to read the context from
                if [ -n "$matched_yid" ] && yazi_tmp=$(${pkgs.coreutils}/bin/mktemp -d "''${XDG_RUNTIME_DIR:-/tmp}/hc-yazi-ask.XXXXXX"); then
                  ${pkgs.coreutils}/bin/chmod 700 "$yazi_tmp" || true
                  fifo="$yazi_tmp/reply.fifo"
                  ${pkgs.coreutils}/bin/mkfifo -m 600 "$fifo" || true
                  ${pkgs.yazi}/bin/ya emit-to "$matched_yid" plugin hc-context "$fifo" >/dev/null 2>&1 || true
                  snap_json=$(${pkgs.coreutils}/bin/timeout 0.4 ${pkgs.coreutils}/bin/cat "$fifo" 2>/dev/null || true)

                  if [ -n "$snap_json" ]; then
                    cwd=$(${pkgs.jq}/bin/jq -r '.cwd // ""' <<<"$snap_json" 2>/dev/null || true)
                    mapfile -t targets < <(${pkgs.jq}/bin/jq -r '
                      (.selected | if type == "array" then . else [] end) as $sel
                      | if ($sel | length) > 0 then $sel[]
                        elif (.hovered // "") != "" then .hovered
                        elif (.cwd // "") != "" then .cwd
                        else empty end
                    ' <<<"$snap_json" 2>/dev/null || true)

                    if [ "''${#targets[@]}" -gt 0 ]; then
                      files=()
                      images=()
                      manifest_lines=()
                      dir_targets=()
                      need_manifest=0

                      for t in "''${targets[@]}"; do
                        abs=$(${pkgs.coreutils}/bin/realpath -s -- "$t" 2>/dev/null || printf '%s' "$t")
                        if [ -d "$abs" ]; then
                          need_manifest=1
                          manifest_lines+=("- $abs [directory]")
                          dir_targets+=("$abs")
                        elif [ -f "$abs" ]; then
                          size=$(${pkgs.coreutils}/bin/stat -c '%s' -- "$abs" 2>/dev/null || printf '0')
                          mime=$(${pkgs.file}/bin/file --brief --mime-type -- "$abs" 2>/dev/null || true)
                          attached=0
                          if [ "$size" -gt 0 ] && [ $(( ''${#files[@]} + ''${#images[@]} )) -lt 7 ]; then
                            case "$mime" in
                              image/png|image/jpeg|image/gif|image/webp)
                                if [ "$size" -le 10485760 ]; then
                                  images+=("$abs")
                                  attached=1
                                fi
                                ;;
                              *)
                                if [ "$size" -le 524288 ] \
                                  && LC_ALL=C ${pkgs.gnugrep}/bin/grep -Iq . -- "$abs" \
                                  && ${pkgs.glibc.bin}/bin/iconv -f UTF-8 -t UTF-8 -- "$abs" >/dev/null 2>&1; then
                                  files+=("$abs")
                                  attached=1
                                fi
                                ;;
                            esac
                          fi
                          if [ "$attached" -eq 0 ]; then
                            need_manifest=1
                            manifest_lines+=("- $abs [file: ''${mime:-unknown}, ''${size} B, not inlined]")
                          else
                            manifest_lines+=("- $abs [file: ''${mime:-text}, ''${size} B, attached]")
                          fi
                        else
                          need_manifest=1
                          manifest_lines+=("- $abs [unavailable]")
                        fi
                      done

                      if [ "$need_manifest" -eq 1 ]; then
                        ctx_file="$yazi_tmp/yazi-context.txt"
                        {
                          printf '# Yazi Workspace Context\n\n'
                          if [ -n "$cwd" ]; then
                            printf 'Current directory: %s\n' "$cwd"
                          fi
                          printf 'Focused / selected paths (%d):\n' "''${#targets[@]}"
                          printf '%s\n' "''${manifest_lines[@]}"
                          dir_count=0
                          for d in "''${dir_targets[@]}"; do
                            if [ "$dir_count" -ge 3 ]; then
                              break
                            fi
                            dir_count=$((dir_count + 1))
                            printf '\n## Directory listing: %s\n' "$d"
                            ${pkgs.coreutils}/bin/ls -la -- "$d" 2>/dev/null | ${pkgs.coreutils}/bin/head -n 60 || true
                          done
                        } > "$ctx_file"
                        ${pkgs.coreutils}/bin/chmod 600 "$ctx_file"
                        files=("$ctx_file" "''${files[@]}")
                      fi

                      if [ "''${#files[@]}" -gt 0 ]; then
                        attach_files_val="$(printf '%s\n' "''${files[@]}")"$'\n'
                        export HEY_COMPUTER_ATTACH_FILE="$attach_files_val"
                      fi
                      if [ "''${#images[@]}" -gt 0 ]; then
                        attach_images_val="$(printf '%s\n' "''${images[@]}")"$'\n'
                        export HEY_COMPUTER_ATTACH_IMAGE="$attach_images_val"
                      fi

                      if [ "''${#targets[@]}" -eq 1 ]; then
                        single_name=$(${pkgs.coreutils}/bin/basename -- "''${targets[0]}")
                        if [ -d "''${targets[0]}" ]; then
                          if [ "$single_name" = "/" ]; then
                            export HEY_COMPUTER_PROMPT_PREFIX="${hcCopy.ask} about /…"
                          else
                            export HEY_COMPUTER_PROMPT_PREFIX="${hcCopy.ask} about ''${single_name}/…"
                          fi
                        else
                          export HEY_COMPUTER_PROMPT_PREFIX="${hcCopy.ask} about ''${single_name}…"
                        fi
                      elif [ "$need_manifest" -eq 0 ]; then
                        export HEY_COMPUTER_PROMPT_PREFIX="${hcCopy.ask} about ''${#targets[@]} files…"
                      else
                        export HEY_COMPUTER_PROMPT_PREFIX="${hcCopy.ask} about ''${#targets[@]} selected items…"
                      fi
                    fi
                  fi
                fi
              fi
            fi

            HEY_COMPUTER_REPLY_TO="$reply_to" ${pkgs.rofi}/bin/rofi -modi ask:${scripts.rofi-ask} -show ask -theme-str "entry {placeholder:\"${hcCopy.askPlaceholder}\";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 42;}"
            ;;
        ''}
          ${lib.optionalString hasHeyComputer ''
          history | tasks)
            ${pkgs.rofi}/bin/rofi -i -kb-custom-1 "Alt+r" -kb-custom-2 "Alt+c" -kb-custom-3 "Alt+x" -kb-custom-4 "Alt+m" -kb-custom-5 "Alt+i" -modi history:${scripts.rofi-hey-computer-history} -show history -theme-str "entry {placeholder:\"${hcCopy.searchConversationsPlaceholder}\";}${rowIcons}inputbar{padding: 0 0 0 42;}mainbox{padding: 24% 22%;}"
            ;;
        ''}
          ${lib.optionalString hasHeyComputerLinux ''
          schedules)
            ${pkgs.rofi}/bin/rofi -i -kb-custom-1 "Alt+r" -kb-custom-2 "Alt+p" -kb-custom-3 "Alt+x" -kb-custom-4 "Alt+m" -modi schedules:${scripts.rofi-hey-computer-schedules} -show schedules -theme-str "entry {placeholder:\"${hcCopy.searchSchedulesPlaceholder}\";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 42;}mainbox{padding: 24% 22%;}"
            ;;
          projects)
            ${pkgs.rofi}/bin/rofi -i -kb-custom-1 "Alt+r" -kb-custom-2 "Alt+o" -kb-custom-3 "Alt+p" -kb-custom-4 "Alt+a" -kb-custom-5 "Alt+m" -modi projects:${scripts.rofi-hey-computer-projects} -show projects -theme-str "entry {placeholder:\"${hcCopy.searchProjectsPlaceholder}\";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 42;}mainbox{padding: 24% 22%;}"
            ;;
          coding-history | coding)
            ${pkgs.rofi}/bin/rofi -i -kb-custom-1 "Alt+c" -kb-custom-2 "Alt+m" -modi coding:${scripts.rofi-coding-history} -show coding -theme-str "entry {placeholder:\"${hcCopy.searchCodingPlaceholder}\";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 42;}mainbox{padding: 24% 22%;}"
            ;;
        ''}
          ${lib.optionalString hasHeyComputerDarwin ''
          schedules)
            exec ${heyComputerViewer} --schedules
            ;;
          projects)
            exec ${heyComputerViewer} --projects
            ;;
        ''}
          ${lib.optionalString hasBrowserIntegration ''
          pins | pinned-tabs)
            exec ${scripts.rofi-pinned-tabs}
            ;;
        ''}
          obsidian)
            ${pkgs.rofi}/bin/rofi -modi obsidian:${scripts.rofi-obsidian} -show obsidian${darwinTheme "entry {placeholder:\"Open Obsidian Note...\";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 42;}"}
            ;;
          gitlab)
            ${pkgs.rofi}/bin/rofi -modi gitlab:${scripts.rofi-gitlab-search} -show gitlab${darwinTheme "entry {placeholder:\"Search GitLab MRs...\";}inputbar{padding: 0 0 0 42;}"}
            ;;
          ocr)
            ${scripts.ocr-screenshot}
            ;;
          translate)
            ${scripts.rofi-translate}
            ;;
          *)
            echo "Usage: $0 {ssh|search|emoji|calc|wallpaper|power|bluetooth|buds|cliphist|powermode|nightlight|lights|pins|pinned-tabs|obsidian|gitlab|ocr|wifi|airdrop|remarkable|translate|${lib.optionalString (!host.isDarwin) "ask|"}history|tasks|schedules|projects|coding-history|coding}"
            exit 1
            ;;
        esac
      '';
  };
}
