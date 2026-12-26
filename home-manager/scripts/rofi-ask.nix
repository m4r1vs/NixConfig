/*
Typed Rofi `-modi` front end for hey-computer (`SUPER + a`, `rofi-launch ask`) on
Linux. macOS has the app's own prompt (`helpers.heyComputerViewer --ask`).
Only a search field, with what the question is about below it and Computer in a
pose that fits (views/ask.nix). The environment says more about the question:
- `HEY_COMPUTER_REPLY_TO`, `HEY_COMPUTER_INTERRUPT=1`, `HEY_COMPUTER_PROJECT`,
  `HEY_COMPUTER_ATTACH_FILE` and `HEY_COMPUTER_ATTACH_IMAGE`
- `HEY_COMPUTER_PROMPT_PREFIX`: the placeholder, `HEY_COMPUTER_CONTEXT`: comes
  first in the line below, `HEY_COMPUTER_POSE`: name of the pose
- `HEY_COMPUTER_DEFAULT_{PROMPT,LABEL,HINT}`: a question to choose
Supports composable prefixes in any order:
- `! ` or `/new `     -> `ask --new` (fresh conversation)
- `/deep ` or `/d `   -> `ask --profile deep`
- `/carbon ` or `/c ` -> `ask --profile carbon`
- `/fast `            -> `ask --profile fast`
- `/steer ` or `!steer ` -> `ask --interrupt` (when `HEY_COMPUTER_REPLY_TO` is set)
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
  hcCopy = helpers.heyComputerCopy;
  heyComputer = lib.getExe config.home-manager.users.${systemArgs.username}.programs.hey-computer.package;
  wakeWatcher = helpers.wakeHeyComputerWatcher;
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
        ${helpers.rofiRows}
        ${helpers.rofiQuestion}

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
        interrupt_env="''${HEY_COMPUTER_INTERRUPT:-0}"

        attach_files=()
        attach_images=()
        if [ -n "''${HEY_COMPUTER_ATTACH_FILE:-}" ]; then
          mapfile -d "" attach_files < <(parse_attach_list "$HEY_COMPUTER_ATTACH_FILE")
        fi
        if [ -n "''${HEY_COMPUTER_ATTACH_IMAGE:-}" ]; then
          mapfile -d "" attach_images < <(parse_attach_list "$HEY_COMPUTER_ATTACH_IMAGE")
        fi
        attach_count=$(( ''${#attach_files[@]} + ''${#attach_images[@]} ))

        # Initial invocation: the search field, and one row with the default question
        if [ "$retv" -eq 0 ]; then
          placeholder="''${HEY_COMPUTER_PROMPT_PREFIX:-}"
          if [ -z "$placeholder" ]; then
            if [ -n "$reply_to" ] && [ "$interrupt_env" = "1" ]; then
              placeholder="Steer #''${reply_to}…"
            elif [ -n "$reply_to" ]; then
              placeholder="Reply to #''${reply_to}…"
            elif [ "$attach_count" -eq 1 ]; then
              placeholder="${hcCopy.ask} about 1 attachment…"
            elif [ "$attach_count" -gt 1 ]; then
              placeholder="${hcCopy.ask} about ''${attach_count} attachments…"
            else
              placeholder="${hcCopy.askPlaceholder}"
            fi
          fi

          # Two lines: the state of the daemon, and what is going on
          agent="down"
          news=""
          if status_json=$(${heyComputer} status --json 2>/dev/null); then
            mapfile -t parsed_lines < <(jq -r '
              (((.active_threads // []) | length) + (.queued_threads // 0)) as $active_count
              | (.needs_attention_count // 0) as $needs_att
              | (.agent // "ready"),
                ([
                  (if $active_count > 0 then "\($active_count) active" else empty end),
                  (if $needs_att > 0 then "\($needs_att) ${hcCopy.needsInputBadge}" else empty end),
                  (if (.speak // false) == true then "Spoken answers on" else empty end)
                ] | join(" · "))
            ' <<<"$status_json" 2>/dev/null || true)
            agent="''${parsed_lines[0]:-ready}"
            news="''${parsed_lines[1]:-}"
          fi

          pose="''${HEY_COMPUTER_POSE:-}"
          if [ -z "$pose" ]; then
            pose="default"
            if [ -n "$project" ] || [ "$attach_count" -gt 0 ]; then
              pose="with-notebook"
            fi
          fi
          commands="/deep · /fast · /carbon · /new · /speak"
          if [ -n "$reply_to" ]; then
            commands="/steer · /deep · /fast · /carbon"
            pose="with-microphone"
            [ "$interrupt_env" != "1" ] || pose="sending"
          fi
          agent_label=""
          case "$agent" in
            down)
              agent_label="Offline"
              commands=""
              pose="sleepy"
              ;;
            locked)
              agent_label="Keyring locked"
              pose="with-shield"
              ;;
            starting) agent_label="Starting…" ;;
          esac

          context=""
          for part in "$agent_label" "''${HEY_COMPUTER_CONTEXT:-}" "''${project:+Project: $project}" "$news"; do
            [ -z "$part" ] || context+="''${context:+ · }$part"
          done

          # It is one line
          if [ $((''${#context} + ''${#commands})) -gt 78 ]; then
            commands=""
          fi
          if [ "''${#context}" -gt 78 ]; then
            context="''${context:0:77}…"
          fi

          if [ -n "''${HEY_COMPUTER_DEFAULT_PROMPT:-}" ]; then
            ${helpers.rofiLayout "ask-offer"}
          elif [ -n "$reply_to" ]; then
            ${helpers.rofiLayout "ask-reply"}
          else
            ${helpers.rofiLayout "ask"}
          fi
          set_placeholder "$placeholder"
          printf '\000theme\037pose { background-image: @pose-%s; }\n' "$pose"
          case "$agent" in
            down | locked)
              printf '\000theme\037inputbar { background-color: @surface-container-high; } picture { background-image: @cookie9-off; } entry { text-color: @on-surface-variant; placeholder-color: @on-surface-variant; } textbox { text-color: @on-surface-variant; }\n'
              ;;
          esac
          printf "\000message\037<b>%s</b><span alpha='75%%'>%s</span>\n" \
            "$(pango_escape "$context")" "$(pango_escape "''${context:+''${commands:+ · }}$commands")"
          if [ -n "''${HEY_COMPUTER_DEFAULT_PROMPT:-}" ]; then
            rofi_action ask "''${HEY_COMPUTER_DEFAULT_LABEL:-Overview}" "''${HEY_COMPUTER_DEFAULT_HINT:-}" __hc_default__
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
          ${wakeWatcher}
          exit 0
          ;;
        "/distill")
          nohup ${heyComputer} distill </dev/null >/dev/null 2>&1 &
          ${wakeWatcher}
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
        explicit_interrupt=0
        if [ "$interrupt_env" = "1" ]; then
          explicit_interrupt=1
        fi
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
          "/steer "*)
            explicit_interrupt=1
            trimmed=''${trimmed#"/steer "}
            ;;
          "!steer "*)
            explicit_interrupt=1
            trimmed=''${trimmed#"!steer "}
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
          if [ "$explicit_interrupt" -eq 1 ]; then
            args+=(--interrupt)
          fi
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
        ${wakeWatcher}
      '';
  };
}
