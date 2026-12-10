{
  config,
  helpers,
  pkgs,
  systemArgs,
  ...
}: let
  browser = config.home-manager.users.${systemArgs.username}.programs.configured.browser.resolved.default;

  # 1x1 transparent PNG used when no artwork is available so hyprlock's image
  # widget has a valid texture to preload at startup (avoiding a busy redraw
  # loop) and clears stale artwork cleanly when playback stops while locked.
  emptyArt = pkgs.runCommandLocal "hyprlock-empty-art.png" {} ''
    ${pkgs.coreutils}/bin/base64 -d <<'EOF' > "$out"
    iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVQI12NgAAIAAAUAAeImBZsAAAAASUVORK5CYII=
    EOF
  '';
in {
  # `mpris-hyprlock --title|--artist|...` prints one field. `--write-cache DIR`
  # computes everything once and writes one file per field plus a stable
  # `$XDG_CACHE_HOME/hyprlock-art/current` image file for hyprlock to preload.
  mpris-hyprlock = helpers.mkScript {
    name = "mpris-hyprlock";
    runtimeInputs = [pkgs.coreutils pkgs.gawk pkgs.gnugrep];
    text = ''
      # Cheap path for hyprlock labels: just print what the cache service wrote
      if [ "''${1-}" = "--read" ]; then
        exec ${pkgs.coreutils}/bin/cat "''${XDG_RUNTIME_DIR:-/tmp}/hyprlock-mpris/''${2-}" 2>/dev/null
      fi

      ART_DIR="''${XDG_CACHE_HOME:-$HOME/.cache}/hyprlock-art"
      CURRENT_ART="$ART_DIR/current"

      # Keep a stable image path for hyprlock to preload at startup and poll by
      # mtime (no reload_cmd needed). Only rewrite when the source changes or is
      # newer so play/pause events do not trigger redundant texture reloads.
      write_current_art() {
        local target="$1"
        local dir="$2"
        mkdir -p "$ART_DIR" || true
        local src="$target"
        if [[ -z "$src" || ! -s "$src" ]]; then
          src="${emptyArt}"
        fi
        local prev=""
        prev=$(cat "$dir/.artsrc" 2>/dev/null || true)
        if [[ "$src" != "$prev" || ! -s "$CURRENT_ART" || "$src" -nt "$CURRENT_ART" ]]; then
          local tmp=""
          tmp=$(mktemp "$ART_DIR/.current.XXXXXX" || true)
          if [[ -n "$tmp" ]] && cp "$src" "$tmp" && mv -f "$tmp" "$CURRENT_ART"; then
            printf '%s\n' "$src" > "$dir/.artsrc.tmp"
            mv -f "$dir/.artsrc.tmp" "$dir/.artsrc"
          else
            if [[ -n "$tmp" ]]; then
              rm -f "$tmp" || true
            fi
          fi
        fi
      }

      clear_cache() {
        local dir="$1"
        mkdir -p "$dir" || true
        chmod 700 "$dir" || true
        write_current_art "" "$dir"
        for field in title artist length source arturl; do
          : > "$dir/$field"
        done
      }

      if [ "''${1-}" = "--clear-cache" ]; then
        cache_dir="''${2-}"
        if [ -z "$cache_dir" ]; then
          cache_dir="''${XDG_RUNTIME_DIR:-/tmp}/hyprlock-mpris"
        fi
        clear_cache "$cache_dir"
        exit 0
      fi

      players=$(${pkgs.playerctl}/bin/playerctl -l 2>/dev/null || true)

      if [ -z "$players" ]; then
        if [ "''${1-}" = "--write-cache" ]; then
          clear_cache "''${2-}"
          exit 0
        fi
        exit 1
      fi

      PLAYER=""
      SPACING=""
      SOURCE_ICON="   "

      for player in $players; do
        status=$(${pkgs.playerctl}/bin/playerctl -p "$player" status 2>/dev/null || true)
        if [ "$status" = "Playing" ]; then
          PLAYER="$player"
          break
        fi
      done

      if [[ -z "$PLAYER" ]]; then
        for player in $players; do
          status=$(${pkgs.playerctl}/bin/playerctl -p "$player" status 2>/dev/null || true)
          if [ "$status" = "Paused" ]; then
            PLAYER="$player"
            break
          fi
        done
      fi

      if [[ -z "$PLAYER" ]]; then
      	PLAYER="$(${pkgs.playerctl}/bin/playerctl metadata | head -n 1 | awk -F' ' '{print $1}' || true)"
      fi

      # Empty output, not a failure, when the player lacks the field
      get_metadata() {
      	${pkgs.playerctl}/bin/playerctl --player=$PLAYER metadata --format "{{ $1 }}" 2>/dev/null || true
      }

      # grep reads all of playerctl's output, so pipefail can't trip on SIGPIPE
      is_playing() {
        ${pkgs.playerctl}/bin/playerctl --player=$PLAYER status | grep "Playing" >/dev/null
      }

      get_status_icon() {
        if is_playing; then
          echo "  "
        else
          echo "  "
        fi
      }

      get_status_text() {
        if is_playing; then
          echo ""
        else
          echo "(paused)"
        fi
      }

      if [[ "$PLAYER" == *"${browser.mprisName}"* ]]; then
          SOURCE_ICON=" 󰖟 "
      elif [[ "$PLAYER" == *"spotify"* ]]; then
          SOURCE_ICON="  "
      elif [[ "$PLAYER" == *"kdeconnect"* ]]; then
          SOURCE_ICON="  "
      elif [[ "$PLAYER" == *"mpv"* ]]; then
          SOURCE_ICON="  "
      elif [[ "$PLAYER" == *"de"* ]]; then
          SOURCE_ICON="  "
      else
          SOURCE_ICON="  "
      fi

      url=$(get_metadata "mpris:artUrl")
      ART_PATH=""
      if [ -n "$url" ]; then
        if [[ "$url" == file://* ]]; then
          ART_PATH=''${url#file://}
        elif [[ "$url" == http* ]]; then
          url_hash=$(echo -n "$url" | sha256sum | cut -d ' ' -f 1)
          mkdir -p "$ART_DIR" || true
          ART_PATH="$ART_DIR/''${url_hash}.jpeg"
          if [ ! -s "$ART_PATH" ]; then
            tmp=$(mktemp "$ART_DIR/.dl.XXXXXX" || true)
            if [[ -n "$tmp" ]] && ${pkgs.wget}/bin/wget -q --timeout=2 --tries=1 -O "$tmp" "$url" && [ -s "$tmp" ]; then
              mv -f "$tmp" "$ART_PATH" || true
            else
              if [[ -n "$tmp" ]]; then
                rm -f "$tmp" || true
              fi
              ART_PATH=""
            fi
          fi
        fi
      fi

      if [[ -n "$ART_PATH" && -f "$ART_PATH" ]]; then
        dimensions=$(${pkgs.imagemagick}/bin/identify -format "%w %h" "$ART_PATH" 2>/dev/null || true)
        if [[ -n "$dimensions" ]]; then
          width=$(echo "$dimensions" | cut -d ' ' -f 1)
          height=$(echo "$dimensions" | cut -d ' ' -f 2)
          is_widescreen=$(echo "scale=2; $width / $height > 1.4" | ${pkgs.bc}/bin/bc || true)
          if [[ "$is_widescreen" -eq 1 ]]; then
            SPACING="                     "
          fi
        fi
      fi

      field() {
      case "$1" in
      --title)
      	title=$(get_metadata "xesam:title")
      	album=$(get_metadata "xesam:album")
      	if [ -z "$album" ]; then
      		echo "$SPACING$title"
      	else
      		echo "$SPACING$title - $album"
      	fi
      	;;
      --arturl)
        echo "$ART_PATH"
      	;;
      --artist)
      	artist=$(get_metadata "xesam:artist")
      	if [ -z "$artist" ]; then
      		echo ""
      	else
      		echo "$SPACING$artist"
      	fi
      	;;
      --length)
      	length=$(get_metadata "mpris:length")
      	if [ -z "$length" ]; then
      		echo ""
      	else
      		echo "$SPACING$(echo "scale=2; $length / 1000000 / 60" | ${pkgs.bc}/bin/bc) min. $(get_status_text)"
      	fi
      	;;
      --status)
        echo "$(get_status_icon)"
      	;;
      --album)
      	album=$(get_metadata "xesam:album")
      	if [[ -n $album ]]; then
      		echo "$album"
      	else
      		echo ""
      	fi
      	;;
      --source)
        title=$(get_metadata "xesam:title")
        if [ -z "$title" ]; then
          echo ""
        else
          echo "$SOURCE_ICON"
        fi
      	;;
      *)
      	echo "Invalid option: $1"
      	echo "Usage: $0 --title | --arturl | --artist | --length | --album | --source | --write-cache DIR | --clear-cache [DIR]"
      	exit 1
      	;;
      esac
      }

      if [ "''${1-}" = "--write-cache" ]; then
        write_current_art "$ART_PATH" "''${2-}"
        for name in title artist length source arturl; do
          field "--$name" > "''${2-}/.$name.tmp"
          mv "''${2-}/.$name.tmp" "''${2-}/$name"
        done
      else
        field "''${1-}"
      fi
    '';
  };
}
