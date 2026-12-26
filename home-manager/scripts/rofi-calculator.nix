/*
`rofi-launch calc`: asks Wolfram|Alpha, and Computer if it has no answer or the
question starts with `.` (or How, how, paste, Paste).

On Linux the question runs in the background (helpers.rofiQuestion), so the
window shows what it waits for and Esc works. macOS asks while its picker waits,
and opens ChatGPT instead of asking Computer.
*/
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

  copyAnswer = ''
    ${helpers.clipboard.copy} <"$answer_file" >/dev/null
    result="$(<"$answer_file")"
    if [ "''${#result}" -gt 120 ]; then
      result="''${result:0:120}…"
    fi
    ${scripts.nixos-notify} -u low -n nix-mascot-with-clipboard -e -t 2000 -- "Copied Result" "$result" || true
    ${helpers.playSound "clipboard"}
  '';

  linux = let
    # On hosts without Computer, the view promises too much
    hint = "Wolfram|Alpha first, then ${ai} · start with . to ask ${ai} directly";
    ai =
      if hasHeyComputer
      then hcCopy.ai
      else "ChatGPT";
    view = name: ''
      ${helpers.rofiLayout name}
      ${lib.optionalString (!hasHeyComputer) ''
        printf "\000theme\037textbox-hint { content: \"<span alpha='75%%'>${hint}</span>\"; }\n"
      ''}
    '';
    # The first key gets lost if it comes right after the virtual keyboard
    wtype = "${pkgs.wtype}/bin/wtype -s 100 --";
  in
    # bash
    ''
      job_root="''${XDG_RUNTIME_DIR:-/tmp}/rofi-calculator"
      answer_file="$job_root/answer.txt"

      ${helpers.rofiRows}
      ${helpers.rofiQuestion}
      ${helpers.rofiJobs}

      # Files of a job: input, stage (what it waits for), and from Computer turn_id.
      # The result is in answer, or the file web or failed is there instead
      ask() {
        local input query response
        input=$(<"$job/input")
        case "$input" in
          "How "* | "how "* | "paste "* | "Paste "* | ". "*)
            ask_computer "$input"
            return
            ;;
        esac
        printf 'Wolfram|Alpha' >"$job/stage"
        query=$(jq -rn --arg q "$input" '$q|@uri')
        response=$(curl -s --connect-timeout 3 --max-time 6 "https://api.wolframalpha.com/v1/result?appid=5H4A34-8PTG87GH54&units=metric&i=$query" || true)
        # The API answers in plain text, so match with and without quotes
        if [[ "$response" == *"No short answer available"* ]]; then
          printf '%s' "$query" >"$job/web"
        elif [ -n "$response" ] && [[ "$response" != *"Wolfram|Alpha did not understand your input"* ]]; then
          printf '%s' "$response" >"$job/answer"
        elif job_window; then
          ask_computer "$input"
        fi
      }

      ask_computer() {
        local question="$1"
        if [[ "$question" == ". "* ]]; then
          question="''${question#. }"
          question="''${question#"''${question%%[![:space:]]*}"}"
        fi
        printf '%s' "$question" >"$job/failed"
        ${lib.optionalString hasHeyComputer ''
        local prompt answer
        printf '${hcCopy.ai}' >"$job/stage"
        prompt=$(printf '%s\n\nQuestion: %s' \
          "Answer concisely in plain text with no markdown formatting, no code fences, and no preamble, so the result can be copied or typed directly. If the answer is a value, command, formula, or short phrase, output only that. Do not run commands with side effects." \
          "$question")
        if answer=$(printf '%s' "$prompt" | timeout 30 ${heyComputer} ask --profile fast --new --print --source typed 2>/dev/null) \
          && [ -n "$answer" ]; then
          ${heyComputer} last --json 2>/dev/null | jq -r '.id // ""' >"$job/turn_id" 2>/dev/null || true
          printf '%s' "$answer" >"$job/answer"
        fi
      ''}
      }

      # Without the dot for Computer
      question() {
        cat "$job/failed" 2>/dev/null || cat "$job/input"
      }

      show_waiting() {
        local stage
        stage=$(cat "$job/stage" 2>/dev/null || true)
        rofi_reading "Asking''${stage:+ $stage}…" "" "$(question)"
        job_waits
      }

      show_answer() {
        actions() {
          rofi_action copy "Copy" "To the clipboard" copy
          rofi_action continue "Continue" "With this answer" type-keep
          rofi_action type "Type" "And close" type-exit
        }
        printf '\000data\037answer:%s\n' "$job"
        printf '\000keep-filter\037false\n'
        if [ -f "$job/turn_id" ]; then
          ${view "calc-computer"}
          rofi_reading "${hcCopy.ai}" "$(question)" "$(<"$answer_file")"
          actions
          rofi_action window "${hcCopy.openInApp}" "" open-viewer
        else
          ${view "calc-answer"}
          rofi_reading "Wolfram|Alpha" "$(question)" "$(<"$answer_file")"
          actions
        fi
      }

      show_job() {
        if [ ! -f "$job/done" ]; then
          show_waiting
        elif [ -f "$job/answer" ]; then
          cp "$job/answer" "$answer_file"
          show_answer
        elif [ -f "$job/web" ]; then
          ${scripts.nixos-notify} -u low -n nix-mascot-thinking -e -t 2000 "No Short Answer" "I'm opening the website for you..." || true
          (${helpers.openUrl} "https://wolframalpha.com/input?i=$(<"$job/web")") </dev/null >/dev/null 2>&1 &
        else
          ${
        if hasHeyComputer
        then ''
          printf '\000data\037answer:%s\n' "$job"
          printf '\000keep-filter\037false\n'
          ${view "calc-failed"}
          rofi_reading "$(<"$job/failed")" "" "${hcCopy.ai} is unavailable"
          rofi_action web "Open in ChatGPT" "With the same question" open-chatgpt
        ''
        else ''
          ${scripts.nixos-notify} -u low -n nix-mascot-thinking -e -t 2000 -- "Asking OpenAI..." "$(<"$job/failed")" || true
          open_chatgpt
        ''
      }
        fi
      }

      open_chatgpt() {
        local question
        question=$(jq -rn --rawfile q "$job/failed" '$q|@uri')
        (${helpers.openUrl} "https://chatgpt.com/?q=$question") </dev/null >/dev/null 2>&1 &
      }

      job="''${ROFI_DATA:-}"
      job="''${job#*:}"

      case "''${ROFI_RETV:-0}" in
        0)
          rm -rf "$job_root"
          ${view "calc"}
          rofi_hint "${hint}"
          ;;
        28) show_job ;;
        2)
          input="''${1-}"
          [ -n "$input" ] && [ "$input" != ". " ] || exit 0
          job_start "$input" ask
          ${view "calc-working"}
          show_waiting
          ;;
        1)
          case "''${ROFI_INFO:-}" in
            copy)
              ${copyAnswer}
              ;;
            type-exit)
              ${wtype} "$(<"$answer_file")" </dev/null >/dev/null 2>&1 &
              ;;
            type-keep)
              # rofi has the keyboard, so this is the start of the next question
              answer=$(tr '\r\n' '  ' <"$answer_file")
              ${wtype} "$answer" </dev/null >/dev/null 2>&1 &
              show_answer
              ;;
            ${lib.optionalString hasHeyComputer ''
        open-viewer)
          turn_id=$(<"$job/turn_id")
          view=(last --open)
          if [[ "$turn_id" =~ ^[0-9]+$ ]]; then
            view=(view --turn-id "$turn_id")
          fi
          nohup ${pkgs.systemd}/bin/systemd-run --user --scope --quiet --collect -- \
            ${heyComputer} "''${view[@]}" </dev/null >/dev/null 2>&1 &
          ;;
      ''}
            open-chatgpt) open_chatgpt ;;
          esac
          ;;
      esac
    '';

  darwin = let
    skhd = "${pkgs.skhd-zig}/bin/skhd";
  in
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
            printf '  … (Select Copy for full answer)\000nonselectable\037true\n'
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
            (sleep 0.05 && ${skhd} -t "$to_be_typed") </dev/null >/dev/null 2>&1 &
            exit 0
            ;;
          type-keep)
            if [ -f "$answer_file" ]; then
              to_be_typed=$(cat "$answer_file" 2>/dev/null || true)
            else
              to_be_typed="''${input#* }"
            fi
            ${skhd} -t "$to_be_typed" >/dev/null 2>&1 || true
            # The picker stays open as long as there are rows
            render_answer "$to_be_typed"
            exit 0
            ;;
          *)
            exit 0
            ;;
        esac
      fi

      if [ "$input" = "Copied!" ] || [ "$input" = "Goodbye" ]; then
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
        /usr/bin/killall rofi 2>/dev/null || true
        exit 0
      elif [ -z "$RESPONSE" ] || [[ "$RESPONSE" == *"Wolfram|Alpha did not understand your input"* ]]; then
        ${scripts.nixos-notify} -u low -n nix-mascot-thinking -e -t 2000 -- "Asking OpenAI..." "$input" || true
          (${helpers.openUrl} "https://chatgpt.com/?q=$QUERY") </dev/null >/dev/null 2>&1 &
          /usr/bin/killall rofi 2>/dev/null || true
          exit 0
      else
        render_answer "$RESPONSE"
      fi
    '';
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
      if host.isDarwin
      then darwin
      else linux;
  };
}
