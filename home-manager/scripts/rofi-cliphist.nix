{
  pkgs,
  scripts,
  helpers,
  ...
}: {
  rofi-cliphist = helpers.mkScript {
    name = "rofi-cliphist";
    runtimeInputs = with pkgs; [cliphist coreutils gawk rofi wl-clipboard wl-copy-files];
    text = ''
      pastebin_process() {
        local output=""
        local lines=()
        local total_lines i line decoded_line
        mapfile -t lines
        total_lines=''${#lines[@]}
        for ((i = 0; i < total_lines; i++)); do
          line="''${lines[$i]}"
          decoded_line="$(printf '%s\t' "$line" | cliphist decode)"
          if [ "$i" -lt $((total_lines - 1)) ]; then
            printf -v output '%s%s\n' "$output" "$decoded_line"
          else
            printf -v output '%s%s' "$output" "$decoded_line"
          fi
        done
        printf '%s' "$output"
      }

      urldecode() {
        local s="''${1//\\/\\\\}"
        s="''${s//%/\\x}"
        printf '%b' "$s"
      }

      try_copy_file_uri_list() {
        local content="$1"
        local line uri path
        local paths=()
        while IFS= read -r line || [ -n "$line" ]; do
          line="''${line%$'\r'}"
          [ -n "$line" ] || continue
          case "$line" in
            \#*) continue ;;
            file:///*)
              uri="''${line#file://}"
              path="$(urldecode "$uri")"
              [ -e "$path" ] || [ -L "$path" ] || return 1
              paths+=("$path")
              ;;
            *)
              return 1
              ;;
          esac
        done <<<"$content"
        [ ''${#paths[@]} -gt 0 ] || return 1
        wl-copy-files -- "''${paths[@]}"
      }

      checkContent() {
        local line="" imdx temprev
        IFS= read -r line || true
        if [[ "$line" == *"[[ binary data"* ]]; then
          printf '%s\n' "$line" | cliphist decode | wl-copy
          imdx="''${line%%$'\t'*}"
          temprev="$tmp_dir/preview_''${imdx}"
          wl-paste >"$temprev" || true
          ${helpers.playSound "clipboard"}
          ${scripts.nixos-notify} -u low -e -a "Pastebin:" "File Copied" -i "$temprev" -t 2000 || true
          return 1
        fi
      }

      tmp_dir="''${XDG_RUNTIME_DIR:-/tmp}/cliphist"
      install -d -m 700 "$tmp_dir"

      prog='
      /^[0-9]+\s<meta http-equiv=/ { next }
      match($0, /^([0-9]+)\s(\[\[\s)?binary.*(jpg|jpeg|png|bmp)/, grp) {
          out = tmp_dir "/" grp[1] "." grp[3]
          system("[ -s \"" out "\" ] || printf \"%s\\t\" " grp[1] " | cliphist decode > \"" out "\"")
          printf "%s\0icon\x1f%s\n", $0, out
          next
      }
      { print }
      '

      selected_item=$(
        cliphist list \
          | gawk -v tmp_dir="$tmp_dir" "$prog" \
          | rofi -dmenu -show-icons -multi-select -i -display-columns 2 -theme-str 'entry{placeholder:"Search your Clipboard...";}element{children:[element-text,element-icon];}inputbar{padding: 0 0 0 0;}' -ballot-selected-str " " -ballot-unselected-str " " \
          || true
      )
      [ -n "$selected_item" ] || exit 0

      # checkContent returns 1 for binary data (images), which it has already
      # decoded onto the clipboard
      if ! printf '%s\n' "$selected_item" | checkContent; then
        ${scripts.paste-string}
        exit 0
      fi

      decoded_content="$(pastebin_process <<<"$selected_item")"
      if ! try_copy_file_uri_list "$decoded_content"; then
        printf '%s' "$decoded_content" | wl-copy
      fi
      ${scripts.paste-string}
    '';
  };
}
