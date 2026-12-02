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
        set_placeholder() {
          local escaped
          escaped=$(printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g')
          printf '\000theme\037entry { placeholder: "%s"; }\n' "$escaped"
        }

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

        # Initial invocation: emit only the dynamic placeholder (zero rows, like calc,
        # unless HEY_COMPUTER_DEFAULT_PROMPT provides a 1-row Enter default).
        if [ "$retv" -eq 0 ]; then
          prompt_prefix="''${HEY_COMPUTER_PROMPT_PREFIX:-}"
          default_prompt="''${HEY_COMPUTER_DEFAULT_PROMPT:-}"
          default_label="''${HEY_COMPUTER_DEFAULT_LABEL:-Overview (press Enter)}"
          placeholder="Ask Computer..."
          if [ -n "$project" ]; then
            placeholder="Ask Computer [''${project}]..."
          fi
          if status_json=$(${heyComputer} status --json 2>/dev/null); then
            if parsed=$(jq -r \
              --arg prompt_prefix "$prompt_prefix" \
              --arg reply_to "$reply_to" \
              --arg project "$project" \
              --argjson attach_count "$attach_count" '
              (if (.background_running // 0) > 0 and (.background_queued // 0) > 0 then
                  " [\(.background_running) bg, \(.background_queued) queued]"
                elif (.background_running // 0) > 0 then
                  " [\(.background_running) bg]"
                elif (.background_queued // 0) > 0 then
                  " [\(.background_queued) queued]"
                else "" end) as $bg
              | if $prompt_prefix != "" then
                  if ($prompt_prefix | endswith("...")) then
                    "\($prompt_prefix | .[0:-3])\($bg)..."
                  else
                    "\($prompt_prefix)\($bg)"
                  end
                elif $reply_to != "" then
                  "Reply to #\($reply_to)\($bg)..."
                elif $project != "" then
                  if $attach_count == 1 then
                    "Ask Computer [\($project)] about 1 attachment\($bg)..."
                  elif $attach_count > 1 then
                    "Ask Computer [\($project)] about \($attach_count) attachments\($bg)..."
                  else
                    "Ask Computer [\($project)]\($bg)..."
                  end
                elif $attach_count == 1 then
                  "Ask Computer about 1 attachment\($bg)..."
                elif $attach_count > 1 then
                  "Ask Computer about \($attach_count) attachments\($bg)..."
                elif .running != null then
                  "Ask Computer (replaces current, or /bg)\($bg)..."
                elif .follow_up_secs != null then
                  "Follow up\($bg)..."
                elif .agent == "locked" then
                  "Ask Computer (keyring locked)\($bg)..."
                elif .agent == "starting" then
                  "Ask Computer (starting…)\($bg)..."
                elif .agent == "down" then
                  "Ask Computer (offline)..."
                else
                  "Ask Computer\($bg)..."
                end
            ' <<<"$status_json" 2>/dev/null); then
              placeholder="$parsed"
            fi
          else
            if [ -n "$project" ]; then
              placeholder="Ask Computer [''${project}] (offline)..."
            else
              placeholder="Ask Computer (offline)..."
            fi
          fi
          set_placeholder "$placeholder"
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
          pkill -USR1 -f 'waybar-hey-computer watch' 2>/dev/null || true
          exit 0
          ;;
        "/distill")
          nohup ${heyComputer} distill </dev/null >/dev/null 2>&1 &
          pkill -USR1 -f 'waybar-hey-computer watch' 2>/dev/null || true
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
        pkill -USR1 -f 'waybar-hey-computer watch' 2>/dev/null || true
      '';
  };
}
