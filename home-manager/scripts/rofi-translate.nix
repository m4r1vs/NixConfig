/*
`rofi-launch translate` of macOS: translates the clipboard, or what is typed. A
prefix is the language (`de:`, otherwise English). The picker closes first, and a
notification has the result. Linux has pkgs/menus.
*/
{
  pkgs,
  scripts,
  helpers,
  lib,
  host,
  ...
}: let
  notify = icon: time: "${scripts.nixos-notify} -u low -n ${icon} -e -t ${toString time} -h string:synchronous:translation";
in
  lib.optionalAttrs host.isDarwin {
    rofi-translate = helpers.mkScript {
      name = "rofi-translate";
      runtimeInputs = [
        pkgs.translate-shell
        pkgs.rofi
        pkgs.coreutils
        pkgs.gnused
        pkgs.gnugrep
        pkgs.gawk
      ];
      text =
        # bash
        ''
          CLIP_LABEL="Translate Clipboard: "

          notify_result() {
            local title="$1"
            local body="$2"
            local preview="$body"
            if [ "''${#preview}" -gt 240 ]; then
              preview="''${preview:0:240}…"
            fi
            ${notify "nix-mascot-with-clipboard" 2000} "$title" "$preview" || true
          }

          # Try to safely get clipboard content, limiting the size and removing newlines for a one-line preview
          clipboard_raw=$(${helpers.clipboard.paste} 2>/dev/null || true)
          clipboard_preview=$(printf '%s' "$clipboard_raw" | tr '\r\n\t' '   ' | sed 's/[[:space:]]\{2,\}/ /g; s/^ //; s/ $//' | cut -c 1-50)

          ${helpers.rofiRows}

          # Using -p "Translate" and allowing custom typing
          chosen=$(
            if [ -n "$clipboard_preview" ]; then
              rofi_row translate "''${CLIP_LABEL}''${clipboard_preview}"
            fi | ${pkgs.rofi}/bin/rofi -dmenu -i -p "Translate" -mesg 'en (default) • lang:text for target language' -theme-str 'entry {placeholder:"Translate text…";} window {width: 600px;}' || true
          )

          if [ -z "$chosen" ]; then
            exit 0
          fi

            if [[ "$chosen" == "$CLIP_LABEL"* ]]; then
              text_to_translate="$clipboard_raw"
            else
              text_to_translate="$chosen"
            fi

            if [ -n "$text_to_translate" ]; then
              ${scripts.nixos-notify} -u low -n nix-mascot-thinking -e -t 100000 -h string:synchronous:translation "Translating…" "Please wait…" || true

              # Check if user provided target language like "de:hello world"
              if [[ "$text_to_translate" =~ ^([a-zA-Z]{2,3}):(.*)$ ]]; then
                target_lang="''${BASH_REMATCH[1]}"
                text="''${BASH_REMATCH[2]}"
                translation=$(${pkgs.translate-shell}/bin/trans -b -t "$target_lang" "$text" 2>/dev/null || true)
              else
                translation=$(${pkgs.translate-shell}/bin/trans -b "$text_to_translate" 2>/dev/null || true)
              fi

              if [ -z "$translation" ]; then
                ${scripts.nixos-notify} -u low -n nix-mascot-panicked -e -t 3000 -h string:synchronous:translation "Translation Failed :/" "Could not translate text." || true
                exit 1
              fi

              printf '%s' "$translation" | ${helpers.clipboard.copy}
              ${helpers.playSound "clipboard"}
              notify_result " Copied Translation:" "$translation"
            fi
        '';
    };
  }
