/*
`rofi-launch calc` of macOS: asks Wolfram|Alpha, and opens ChatGPT if it has no
answer or the question starts with `.` (or How, how, paste, Paste). It asks while
its picker waits. Linux has pkgs/menus, which asks Computer instead.
*/
{
  pkgs,
  lib,
  helpers,
  scripts,
  host,
  ...
}: let
  skhd = "${pkgs.skhd-zig}/bin/skhd";
in
  lib.optionalAttrs host.isDarwin {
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
    };
  }
