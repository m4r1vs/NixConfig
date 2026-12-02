{
  pkgs,
  scripts,
  lib,
  host,
  ...
}: {
  rofi-wallpaper = pkgs.writeShellScript "rofi-wallpaper" ''
    WALLPAPER_DIR="$HOME/Pictures/Wallpapers"
    mkdir -p "$WALLPAPER_DIR"

    # Construct options with icons for rofi
    OPTIONS=""
    FILES=()
    for file in "$WALLPAPER_DIR"/*; do
        [ -e "$file" ] || continue
        filename=$(basename "$file")
        case "$filename" in
            *.jpg|*.jpeg|*.png|*.webp|*.gif|*.heic|*.HEIC)
                display_name=$(echo "$filename" | sed -E 's/\.[^.]+$//; s/[_-]/ /g')
                FILES+=("$filename")
                if [ -z "$OPTIONS" ]; then
                    OPTIONS="$display_name\0icon\x1f$file"
                else
                    OPTIONS="$OPTIONS\n$display_name\0icon\x1f$file"
                fi
                ;;
        esac
    done

    CHOICE_INDEX=$(echo -e "$OPTIONS" | ${pkgs.rofi}/bin/rofi -dmenu -i -p "Wallpaper" \
        -format i \
        -show-icons \
        -theme-str "window { padding: 15% 25%; } listview { dynamic: true; columns: 3; lines: 4; spacing: 20px; layout: vertical; flow: horizontal; } element { orientation: vertical; padding: 10px; } element-icon { size: 200px; } element-text { enabled: true; horizontal-align: 0.5; } icon-current-entry { enabled: false; } inputbar { padding: 0 0 20px 0; }")

    if [ -z "$CHOICE_INDEX" ] || [ "$CHOICE_INDEX" -lt 0 ]; then
        exit 0
    fi

    CHOICE="''${FILES[$CHOICE_INDEX]}"
    WALLPAPER="$WALLPAPER_DIR/$CHOICE"
    if [ -f "$WALLPAPER" ]; then
        ${scripts.custom-wallpaper-theme} "$CHOICE"
        ${scripts.nixos-notify} -u low -e -i "$WALLPAPER" -h string:synchronous:wallpaper-change -t 1800 "New Wallpaper:" "$CHOICE"
        ln -sfn "$WALLPAPER" "$HOME/.active_wallpaper.jpg"
        ${
      if host.isDarwin
      then ''
        /usr/bin/osascript <<EOF
        tell application "System Events"
            set desktopCount to count of desktops
            repeat with i from 1 to desktopCount
                set picture of desktop i to POSIX file "$WALLPAPER"
            end repeat
        end tell
        EOF
      ''
      else if host.isX11
      then ''
        ${pkgs.feh}/bin/feh --bg-fill "$WALLPAPER"
      ''
      else ''
        ${lib.getExe pkgs.awww} img "$WALLPAPER" --transition-type none
      ''
    }
    fi
  '';
}
