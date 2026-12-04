/*
Typed Rofi `-modi` front end for hey-computer (`SUPER + a`, `rofi-launch ask`).
Matches `rofi-calculator`'s minimalist single-bar layout (no initial rows).
Supports composable prefixes in any order:
- `! ` or `/new `     -> `ask --new` (fresh conversation)
- `/deep ` or `/d `   -> `ask --profile deep`
- `/carbon ` or `/c ` -> `ask --profile carbon`
- `/fast `            -> `ask --profile fast`
- `/bg ` or `/task `  -> `ask --background` (background lane)
Special commands:
- `/speak` or `/tts`  -> toggle spoken voice answers
- `/distill`          -> run `hey-computer distill`
- `/memory` or `/mem` -> open `hey-computer view --memory`
*/
{
  pkgs,
  lib,
  config,
  systemArgs,
  helpers,
  ...
}: let
  heyComputer = lib.getExe config.home-manager.users.${systemArgs.username}.programs.hey-computer.package;
in {
  rofi-ask = helpers.mkScript {
    name = "rofi-ask";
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
        ${helpers.rofiPlaceholder}

        parse_attach_list() {
          local raw="$1"
          local sep=':'
          local entry
          [ -n "$raw" ] || return 0
          if [[ "$raw" == *$'\n'* ]]; then
            sep=$'\n'
          fi
          while IFS= read -r -d "$sep" entry || [ -n "$entry" ]; do
            entry="''${entry#"''${entry%%[![:space:]]*}"}"
            entry="''${entry%"''${entry##*[![:space:]]}"}"
            if [ -n "$entry" ]; then
              printf '%s\0' "$entry"
            fi
          done < <(printf '%s' "$raw")
        }

        retv="''${ROFI_RETV:-0}"
        reply_to="''${HEY_COMPUTER_REPLY_TO:-}"
        project="''${HEY_COMPUTER_PROJECT:-}"

        attach_files=()
        attach_images=()
        if [ -n "''${HEY_COMPUTER_ATTACH_FILE:-}" ]; then
          mapfile -d "" attach_files < <(parse_attach_list "$HEY_COMPUTER_ATTACH_FILE")
        fi
        if [ -n "''${HEY_COMPUTER_ATTACH_IMAGE:-}" ]; then
          mapfile -d "" attach_images < <(parse_attach_list "$HEY_COMPUTER_ATTACH_IMAGE")
        fi
        attach_count=$(( ''${#attach_files[@]} + ''${#attach_images[@]} ))

        # Initial invocation: emit dynamic placeholder + optional top message banner
        # (zero rows, like calc, unless HEY_COMPUTER_DEFAULT_PROMPT provides a 1-row Enter default).
        if [ "$retv" -eq 0 ]; then
          prompt_prefix="''${HEY_COMPUTER_PROMPT_PREFIX:-}"
          default_prompt="''${HEY_COMPUTER_DEFAULT_PROMPT:-}"
          default_label="''${HEY_COMPUTER_DEFAULT_LABEL:-Overview (press Enter)}"
          placeholder="Ask Computer..."
          mesg=""
          if status_json=$(${heyComputer} status --json 2>/dev/null); then
            if mapfile -t parsed_lines < <(jq -r \
              --arg prompt_prefix "$prompt_prefix" \
              --arg reply_to "$reply_to" \
              --arg project "$project" \
              --argjson attach_count "$attach_count" '
              (
                if $prompt_prefix != "" then
                  $prompt_prefix
                elif $reply_to != "" then
                  "Reply to #\($reply_to)..."
                elif $attach_count == 1 then
                  "Ask Computer about 1 attachment..."
                elif $attach_count > 1 then
                  "Ask Computer about \($attach_count) attachments..."
                elif .follow_up_secs != null then
                  "Follow up..."
                else
                  "Ask Computer..."
                end
              ) as $placeholder
              | (
                  [
                    (if $project != "" then "Project: \($project)" else empty end),
                    (
                      if .agent == "down" then "Offline"
                      elif .agent == "locked" then "Keyring locked"
                      elif .agent == "starting" then "Starting…"
                      elif .running != null then "Busy (replaces current, or /bg)"
                      elif .follow_up_secs != null then "Follow-up (\(.follow_up_secs | floor)s)"
                      else empty
                      end
                    ),
                    (if (.background_running // 0) > 0 then "\(.background_running) bg" else empty end),
                    (if (.background_queued // 0) > 0 then "\(.background_queued) queued" else empty end),
                    (if (.speak // false) == true then "Speak: ON" else empty end),
                    (if .agent != "down" then "/deep · /fast · /bg · !new · /speak" else empty end)
                  ]
                  | join(" • ")
                ) as $mesg
              | $placeholder, $mesg
            ' <<<"$status_json" 2>/dev/null) && [ "''${#parsed_lines[@]}" -ge 1 ] && [ -n "''${parsed_lines[0]}" ]; then
              placeholder="''${parsed_lines[0]}"
              mesg="''${parsed_lines[1]:-}"
            fi
          else
            if [ -n "$prompt_prefix" ]; then
              placeholder="$prompt_prefix"
            elif [ -n "$reply_to" ]; then
              placeholder="Reply to #''${reply_to}..."
            elif [ "$attach_count" -eq 1 ]; then
              placeholder="Ask Computer about 1 attachment..."
            elif [ "$attach_count" -gt 1 ]; then
              placeholder="Ask Computer about ''${attach_count} attachments..."
            fi
            if [ -n "$project" ]; then
              mesg="Project: ''${project} • Offline"
            else
              mesg="Offline"
            fi
          fi
          set_placeholder "$placeholder"
          if [ -n "$mesg" ]; then
            set_message "$mesg"
          fi
          if [ -n "$default_prompt" ]; then
            printf '%s\0info\037__hc_default__\n' "$default_label"
          fi
          exit 0
        fi

        query="''${1-}"
        trimmed=$(printf '%s' "$query" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
        default_prompt="''${HEY_COMPUTER_DEFAULT_PROMPT:-}"
        if [ "''${ROFI_INFO:-}" = "__hc_default__" ] && [ -n "$default_prompt" ]; then
          trimmed="$default_prompt"
        fi
        if [ -z "$trimmed" ] && [ -n "$default_prompt" ]; then
          trimmed="$default_prompt"
        fi
        [ -n "$trimmed" ] || exit 0

        case "$trimmed" in
        "/speak" | "/tts")
          ${heyComputer} speak toggle >/dev/null 2>&1 || true
          ${helpers.wakeHeyComputerWatcher}
          exit 0
          ;;
        "/distill")
          nohup ${heyComputer} distill </dev/null >/dev/null 2>&1 &
          ${helpers.wakeHeyComputerWatcher}
          exit 0
          ;;
        "/memory" | "/mem")
          nohup ${pkgs.systemd}/bin/systemd-run --user --scope --quiet --collect -- \
            ${heyComputer} view --memory </dev/null >/dev/null 2>&1 &
          exit 0
          ;;
        esac

        args=(ask --source typed)
        explicit_new=0
        while true; do
          case "$trimmed" in
          "! "*)
            args+=(--new)
            explicit_new=1
            trimmed=''${trimmed#"! "}
            ;;
          "/new "*)
            args+=(--new)
            explicit_new=1
            trimmed=''${trimmed#"/new "}
            ;;
          "/deep "*)
            args+=(--profile deep)
            trimmed=''${trimmed#"/deep "}
            ;;
          "/d "*)
            args+=(--profile deep)
            trimmed=''${trimmed#"/d "}
            ;;
          "/carbon "*)
            args+=(--profile carbon)
            trimmed=''${trimmed#"/carbon "}
            ;;
          "/c "*)
            args+=(--profile carbon)
            trimmed=''${trimmed#"/c "}
            ;;
          "/fast "*)
            args+=(--profile fast)
            trimmed=''${trimmed#"/fast "}
            ;;
          "/bg "*)
            args+=(--background)
            trimmed=''${trimmed#"/bg "}
            ;;
          "/task "*)
            args+=(--background)
            trimmed=''${trimmed#"/task "}
            ;;
          *)
            break
            ;;
          esac
          trimmed=$(printf '%s' "$trimmed" | sed 's/^[[:space:]]*//')
        done

        if [ -n "$project" ]; then
          args+=(--project "$project")
        fi
        if [ -n "$reply_to" ] && [ "$explicit_new" -eq 0 ]; then
          args+=(--reply-to "$reply_to")
        fi
        if [ "$attach_count" -gt 0 ] && [ -z "$reply_to" ] && [ "$explicit_new" -eq 0 ]; then
          args+=(--new)
          explicit_new=1
        fi
        for f in "''${attach_files[@]}"; do
          args+=(-f "$f")
        done
        for img in "''${attach_images[@]}"; do
          args+=(-i "$img")
        done

        if [ -z "$trimmed" ] && [ -n "$default_prompt" ]; then
          trimmed="$default_prompt"
        fi
        [ -n "$trimmed" ] || exit 0

        # Suppress stdout (including background task IDs) so Rofi closes cleanly
        printf '%s' "$trimmed" | ${heyComputer} "''${args[@]}" >/dev/null 2>&1 || true
        ${helpers.wakeHeyComputerWatcher}
      '';
  };
}
