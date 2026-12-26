{
  pkgs,
  lib,
  config,
  systemArgs,
  helpers,
  scripts,
  host,
  ...
}: let
  hcCopy = helpers.heyComputerCopy;
  hasHeyComputer =
    (!host.isDarwin)
    && (config.home-manager.users.${systemArgs.username}.programs.configured.hey-computer.enable or false);
  heyComputer = lib.getExe config.home-manager.users.${systemArgs.username}.programs.hey-computer.package;
  typeCmd =
    if host.isDarwin
    then "${pkgs.skhd-zig}/bin/skhd -t"
    else "${pkgs.wtype}/bin/wtype --";
  killallCmd =
    if host.isDarwin
    then "/usr/bin/killall"
    else "${pkgs.psmisc}/bin/killall";
in {
  rofi-calculator = helpers.mkScript {
    name = "rofi-calculator";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.gnused
      pkgs.jq
    ];
    text =
      # bash
      ''
        cache_dir="''${XDG_RUNTIME_DIR:-/tmp}/rofi-calculator"
        answer_file="$cache_dir/answer.txt"

        write_cache_file() {
          local target="$1"
          local content="$2"
          local tmp
          mkdir -p "$cache_dir"
          chmod 700 "$cache_dir"
          tmp=$(mktemp "$cache_dir/.tmp.XXXXXX")
          chmod 600 "$tmp"
          printf '%s' "$content" >"$tmp"
          mv -f "$tmp" "$target"
        }

        render_answer() {
          local raw="$1"
          local is_llm="$2"
          local line_count collapsed preview extra max_len=85

          write_cache_file "$answer_file" "$raw"

          line_count=$(printf '%s\n' "$raw" | wc -l | tr -d '[:space:]')
          collapsed="''${raw//$'\r'/ }"
          collapsed="''${collapsed//$'\n'/ ↵ }"
          collapsed=$(printf '%s' "$collapsed" | sed 's/[[:space:]]\{2,\}/ /g; s/^ //; s/ $//')
          if [ "''${#collapsed}" -gt "$max_len" ]; then
            preview="''${collapsed:0:$max_len}…"
          else
            preview="$collapsed"
          fi
          if [ "$line_count" -gt 1 ]; then
            extra=$((line_count - 1))
            if [ "$extra" -eq 1 ]; then
              preview="$preview (+1 line)"
            else
              preview="$preview (+''${extra} lines)"
            fi
          fi

          printf '󰆏 %s\000info\037copy\n' "$preview"
          printf ' %s\000info\037type-keep\n' "$preview"
          printf ' %s\000info\037type-exit\n' "$preview"
          if [ "$is_llm" -eq 1 ]; then
            printf '󰍉 ${hcCopy.openInApp}\000info\037open-viewer\n'
          fi

          if [ "$line_count" -gt 1 ] || [ "''${#collapsed}" -gt "$max_len" ]; then
            local wrapped total_wrapped shown=0 line
            wrapped=$(printf '%s\n' "$raw" | tr -d '\r' | fold -s -w 76)
            total_wrapped=$(printf '%s\n' "$wrapped" | wc -l | tr -d '[:space:]')
            while IFS= read -r line; do
              shown=$((shown + 1))
              if [ "$shown" -gt 8 ]; then
                break
              fi
              if [ -n "$line" ]; then
                printf '  %s\000nonselectable\037true\n' "$line"
              else
                printf ' \000nonselectable\037true\n'
              fi
            done <<<"$wrapped"
            if [ "$total_wrapped" -gt 8 ]; then
              if [ "$is_llm" -eq 1 ]; then
                printf '  … (${hcCopy.openInApp} for full answer)\000nonselectable\037true\n'
              else
                printf '  … (Select Copy for full answer)\000nonselectable\037true\n'
              fi
            fi
          fi
        }

        retv="''${ROFI_RETV:-0}"
        info="''${ROFI_INFO:-}"

        # Initial open (zero rows, minimalist single-bar layout)
        if [ -z "''${1-}" ]; then
          rm -rf "$cache_dir"
          exit 0
        fi

        input="$*"

        # Selected row (ROFI_RETV=1)
        if [ "$retv" -eq 1 ]; then
          case "$info" in
            copy)
              if [ -f "$answer_file" ]; then
                result="$(<"$answer_file")"
                ${helpers.clipboard.copy} <"$answer_file" >/dev/null
              else
                result="''${input#󰆏 }"
                printf '%s' "$result" | ${helpers.clipboard.copy} >/dev/null
              fi
              if [ "''${#result}" -gt 120 ]; then
                result="''${result:0:120}…"
              fi
              ${scripts.nixos-notify} -u low -n nix-mascot-with-clipboard -e -t 2000 -- "Copied Result" "$result" || true
              ${helpers.playSound "clipboard"}
              exit 0
              ;;
            type-exit)
              if [ -f "$answer_file" ]; then
                to_be_typed=$(cat "$answer_file" 2>/dev/null || true)
              else
                to_be_typed="''${input#* }"
              fi
              (sleep 0.05 && ${typeCmd} "$to_be_typed") </dev/null >/dev/null 2>&1 &
              exit 0
              ;;
            type-keep)
              if [ -f "$answer_file" ]; then
                to_be_typed=$(cat "$answer_file" 2>/dev/null || true)
              else
                to_be_typed="''${input#* }"
              fi
              printf '󰈆 Exit\000info\037exit\n'
              ${typeCmd} "$to_be_typed" >/dev/null 2>&1 || true
              exit 0
              ;;
            ${lib.optionalString hasHeyComputer ''
          open-viewer)
            turn_id=""
            if [ -f "$cache_dir/turn_id" ]; then
              turn_id=$(cat "$cache_dir/turn_id" 2>/dev/null || true)
            fi
            if [[ "$turn_id" =~ ^[0-9]+$ ]]; then
              nohup ${pkgs.systemd}/bin/systemd-run --user --scope --quiet --collect -- \
                ${heyComputer} view --turn-id "$turn_id" </dev/null >/dev/null 2>&1 &
            else
              nohup ${pkgs.systemd}/bin/systemd-run --user --scope --quiet --collect -- \
                ${heyComputer} last --open </dev/null >/dev/null 2>&1 &
            fi
            exit 0
            ;;
          open-chatgpt)
            fallback_q=""
            if [ -f "$cache_dir/last_query" ]; then
              fallback_q=$(cat "$cache_dir/last_query" 2>/dev/null || true)
            fi
            if [ -n "$fallback_q" ]; then
              encoded_q=$(jq -rn --arg q "$fallback_q" '$q|@uri')
              (${helpers.openUrl} "https://chatgpt.com/?q=$encoded_q") </dev/null >/dev/null 2>&1 &
            fi
            exit 0
            ;;
        ''}
            exit)
              exit 0
              ;;
            *)
              exit 0
              ;;
          esac
        fi

        if [ "$input" = "Copied!" ] || [ "$input" = "Goodbye" ] || [ "$input" = "󰈆 Exit" ]; then
          exit 0
        fi

        SKIP_WOLFRAM=0
        first_word=""

        if [[ "$input" == *" "* ]]; then
          first_word="''${input%% *}"
          case "$first_word" in
            How | how | paste | Paste | .)
              SKIP_WOLFRAM=1
              ;;
          esac
        fi

        APPID="5H4A34-8PTG87GH54"
        RESPONSE='"Wolfram|Alpha did not understand your input"'
        QUERY=$(jq -rn --arg q "$input" '$q|@uri')

        if [ "$SKIP_WOLFRAM" -eq 0 ]; then
          RESPONSE=$(curl -s --connect-timeout 3 --max-time 6 "https://api.wolframalpha.com/v1/result?appid=$APPID&units=metric&i=$QUERY" || true)
        fi

        # The API answers in plain text, so match with and without quotes
        if [[ "$RESPONSE" == *"No short answer available"* ]]; then
          ${scripts.nixos-notify} -u low -n nix-mascot-thinking -e -t 2000 "No Short Answer" "I'm opening the website for you..." || true
          (${helpers.openUrl} "https://wolframalpha.com/input?i=$QUERY") </dev/null >/dev/null 2>&1 &
          ${killallCmd} rofi 2>/dev/null || true
          exit 0
        elif [ -z "$RESPONSE" ] || [[ "$RESPONSE" == *"Wolfram|Alpha did not understand your input"* ]]; then
          ${
          if hasHeyComputer
          then ''
            llm_query="$input"
            if [ "$first_word" = "." ]; then
              llm_query="''${input#. }"
              llm_query=$(printf '%s' "$llm_query" | sed 's/^[[:space:]]*//')
            fi
            [ -n "$llm_query" ] || exit 0

            ${scripts.nixos-notify} -u low -n nix-mascot-thinking -e -t 2500 -h string:synchronous:rofi-calc "Asking ${hcCopy.ai}…" "$llm_query" || true

            prompt=$(printf '%s\n\nQuestion: %s' \
              "Answer concisely in plain text with no markdown formatting, no code fences, and no preamble, so the result can be copied or typed directly. If the answer is a value, command, formula, or short phrase, output only that. Do not run commands with side effects." \
              "$llm_query")

            llm_answer=""
            if llm_answer=$(printf '%s' "$prompt" | timeout 30 ${heyComputer} ask --profile fast --new --print --source typed 2>/dev/null) \
              && [ -n "$llm_answer" ]; then
              turn_id=$(${heyComputer} last --json 2>/dev/null | jq -r '.id // ""' 2>/dev/null || true)
              write_cache_file "$cache_dir/turn_id" "$turn_id"
              render_answer "$llm_answer" 1
              exit 0
            else
              write_cache_file "$cache_dir/last_query" "$llm_query"
              printf '󰖟 ${hcCopy.ai} unavailable — Open in ChatGPT\000info\037open-chatgpt\n'
              printf '󰈆 Exit\000info\037exit\n'
              exit 0
            fi
          ''
          else ''
            ${scripts.nixos-notify} -u low -n nix-mascot-thinking -e -t 2000 -- "Asking OpenAI..." "$input" || true
            (${helpers.openUrl} "https://chatgpt.com/?q=$QUERY") </dev/null >/dev/null 2>&1 &
            ${killallCmd} rofi 2>/dev/null || true
            exit 0
          ''
        }
        else
          render_answer "$RESPONSE" 0
        fi
      '';
  };
}
