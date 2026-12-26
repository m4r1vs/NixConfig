{
  helpers,
  pkgs,
  scripts,
  lib,
  host,
  ...
}: let
  # Cropped to the shape of a screen. Linux shows them at 338x190, also on
  # monitors with a scale of 2
  thumb =
    if host.isDarwin
    then {
      size = "480x270";
      suffix = ".16x9.jpg";
    }
    else {
      size = "720x405";
      suffix = ".720x405.jpg";
    };
in {
  rofi-wallpaper = helpers.mkScript {
    name = "rofi-wallpaper";
    runtimeInputs = [pkgs.coreutils pkgs.findutils pkgs.gnused pkgs.imagemagick];
    text = ''
      WALLPAPER_DIR="$HOME/Pictures/Wallpapers"
      THUMB_DIR="''${XDG_CACHE_HOME:-$HOME/.cache}/rofi-wallpaper-thumbs"
      mkdir -p "$WALLPAPER_DIR" "$THUMB_DIR"

      FILES=()
      NAMES=()
      THUMBS=()
      MISSING=()
      for file in "$WALLPAPER_DIR"/*; do
        [ -f "$file" ] || continue
        filename=$(basename "$file")
        case "''${filename,,}" in
          *.jpg|*.jpeg|*.png|*.webp|*.gif|*.heic)
            display_name=$(printf '%s' "$filename" | sed -E 's/\.[^.]+$//; s/[_-]/ /g')
            thumb="$THUMB_DIR/$filename${thumb.suffix}"
            FILES+=("$filename")
            NAMES+=("$display_name")
            THUMBS+=("$thumb")
            if [ ! -s "$thumb" ] || [ "$file" -nt "$thumb" ]; then
              MISSING+=("$file")
            fi
            ;;
        esac
      done

      if [ "''${#FILES[@]}" -eq 0 ]; then
        exit 0
      fi

      # Generate missing or outdated thumbnails in parallel, cropped to the shape of a screen
      if [ "''${#MISSING[@]}" -gt 0 ]; then
        jobs=$(nproc 2>/dev/null || echo 4)
        if [ "$jobs" -gt 8 ]; then
          jobs=8
        fi
        printf '%s\0' "''${MISSING[@]}" | THUMB_DIR="$THUMB_DIR" xargs -0 -n 1 -P "$jobs" \
          ${pkgs.runtimeShell} -c '
            src="$1"
            out="$THUMB_DIR/$(basename "$src")${thumb.suffix}"
            tmp=$(mktemp "$THUMB_DIR/.thumb.XXXXXX") || exit 0
            if magick -quiet -define jpeg:size=1440x810 "''${src}[0]" -auto-orient -thumbnail "${thumb.size}^" -gravity center -extent ${thumb.size} -quality 85 "jpg:$tmp" 2>/dev/null && [ -s "$tmp" ]; then
              mv -f "$tmp" "$out"
            else
              rm -f "$tmp"
            fi
          ' _ || true
      fi

      # Prune cached thumbnails whose source wallpaper was removed
      for thumb in "$THUMB_DIR"/*.jpg; do
        [ -e "$thumb" ] || continue
        base=$(basename "$thumb")
        if [ ! -f "$WALLPAPER_DIR/''${base%${thumb.suffix}}" ]; then
          rm -f "$thumb" || true
        fi
      done

      ${lib.optionalString (!host.isDarwin) ''
        ${helpers.rofiView "wallpaper"}
        # Marks the current wallpaper
        active=()
        current=$(basename "$(readlink "$HOME/.active_wallpaper.jpg" || true)")
        for i in "''${!FILES[@]}"; do
          [ "''${FILES[$i]}" != "$current" ] || active=(-a "$i")
        done
      ''}
      CHOICE_INDEX=$(
        for i in "''${!FILES[@]}"; do
          icon="''${THUMBS[$i]}"
          if [ ! -s "$icon" ]; then
            icon="$WALLPAPER_DIR/''${FILES[$i]}"
          fi
          printf '%s\0icon\x1f%s\n' "''${NAMES[$i]}" "$icon"
        done | ${pkgs.rofi}/bin/rofi -dmenu -i -p "Wallpaper" \
          -format i \
          -show-icons \
          ${
        if host.isDarwin
        then ''-theme-str "mainbox { padding: 15% 25%; } listview { dynamic: true; columns: 3; lines: 4; spacing: 20px; layout: vertical; flow: horizontal; } element { orientation: vertical; padding: 10px; } element-icon { size: 200px; } element-text { enabled: true; horizontal-align: 0.5; } icon-current-entry { enabled: false; } inputbar { padding: 0 0 20px 0; }"''
        else ''"''${rofi_view[@]}" "''${active[@]}"''
      } || true
      )

      if [[ -z "$CHOICE_INDEX" || ! "$CHOICE_INDEX" =~ ^[0-9]+$ || "$CHOICE_INDEX" -ge "''${#FILES[@]}" ]]; then
        exit 0
      fi

      CHOICE="''${FILES[$CHOICE_INDEX]}"
      WALLPAPER="$WALLPAPER_DIR/$CHOICE"
      if [ -f "$WALLPAPER" ]; then
        ${scripts.custom-wallpaper-theme} "$CHOICE"
        ${scripts.nixos-notify} -u low -e -i "$WALLPAPER" -h string:synchronous:wallpaper-change -t 1800 "New Wallpaper:" "$CHOICE" || true
        ln -sfn "$WALLPAPER" "$HOME/.active_wallpaper.jpg"
        ${
        if host.isDarwin
        then ''
          # The AppleScript only reaches the active Space and turns "Show on
          # all Spaces" off, so it is just the fallback for when
          # WallpaperAgent rejects the edited store.
          if ! ${pkgs.darwin-shims}/bin/darwin-shims set-wallpaper "$WALLPAPER"; then
            /usr/bin/osascript <<EOF
          tell application "System Events"
              set desktopCount to count of desktops
              repeat with i from 1 to desktopCount
                  set picture of desktop i to POSIX file "$WALLPAPER"
              end repeat
          end tell
          EOF
          fi
        ''
        else ''
          ${lib.getExe pkgs.awww} img "$WALLPAPER" --transition-type none
        ''
      }
      fi
    '';
  };
}
