{
  pkgs,
  scripts,
  helpers,
  ...
}: let
  rows = pkgs.writers.writePython3 "rofi-cliphist-rows" {
    flakeIgnore = ["E501" "W503"];
  } (builtins.readFile ./rofi-cliphist/rows.py);
in {
  rofi-cliphist = helpers.mkScript {
    name = "rofi-cliphist";
    runtimeInputs = with pkgs; [cliphist coreutils gnugrep rofi wl-clipboard wl-copy-files];
    text = ''
      urldecode() {
        local s="''${1//\\/\\\\}"
        s="''${s//%/\\x}"
        printf '%b' "$s"
      }

      # Files copied in a file manager, if every line of FILE is the URI of one
      try_copy_file_uri_list() {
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
        done <"$1"
        [ ''${#paths[@]} -gt 0 ] || return 1
        wl-copy-files -- "''${paths[@]}"
      }

      # Decoded entries stay in memory, readable only by the user
      umask 077
      tmp_dir="''${XDG_RUNTIME_DIR:-/tmp}/cliphist"
      install -d -m 700 "$tmp_dir"

      # Browsers also store the HTML of what was copied
      mapfile -t entries < <(cliphist list | grep -avP '^[0-9]+\t<meta http-equiv=')

      export ROFI_CLIPHIST_CLIPHIST=${pkgs.cliphist}/bin/cliphist
      export ROFI_CLIPHIST_MAGICK=${pkgs.imagemagick}/bin/magick
      if [ "''${#entries[@]}" -eq 0 ]; then
        ${helpers.rofiView "cliphist-note"}
        rofi -dmenu "''${rofi_view[@]}" -mesg "Nothing was copied yet" </dev/null >/dev/null || true
        exit 0
      fi

      ${helpers.rofiView "cliphist"}
      # Wait for all rows, so the list does not grow in front of the user. The
      # first time they take half a second, then it opens before they are there
      sync=()
      if [ -s "$tmp_dir/rows.json" ]; then
        sync=(-sync)
      fi
      # Not a pipe, as rofi need not wait for the rest of the rows once it has a
      # choice
      index=$(
        rofi "''${sync[@]}" -dmenu -i -markup-rows -show-icons -format i "''${rofi_view[@]}" \
          < <(printf '%s\n' "''${entries[@]}" | ${rows} "$tmp_dir")
      ) || exit 0
      [[ "$index" =~ ^[0-9]+$ ]] && [ "$index" -lt "''${#entries[@]}" ] || exit 0
      entry="''${entries[index]}"

      # Through a file, as a variable would lose some bytes
      chosen="$tmp_dir/chosen"
      cliphist decode "''${entry%%$'\t'*}" >"$chosen"

      # How cliphist lists an image, unless that is what was copied
      image="[[ binary"
      if [[ "''${entry#*$'\t'}" == "$image"* ]] && [ "$(head -c 9 "$chosen" | tr -d '\0')" != "$image" ]; then
        wl-copy <"$chosen"
        ${helpers.playSound "clipboard"}
        ${scripts.nixos-notify} -u low -e -a "Pastebin:" "File Copied" -i "$chosen" -t 2000 || true
        exit 0
      fi

      trap 'rm -f "$chosen"' EXIT
      if ! try_copy_file_uri_list "$chosen"; then
        # Text is text, also if it looks like JSON or HTML
        type=(--type text/plain)
        if grep -qaP '\x00' "$chosen"; then
          type=()
        fi
        wl-copy "''${type[@]}" <"$chosen"
      fi
      ${scripts.paste-string}
    '';
  };
}
