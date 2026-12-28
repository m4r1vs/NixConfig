{
  config,
  helpers,
  pkgs,
  systemArgs,
  ...
}: let
  browser = config.home-manager.users.${systemArgs.username}.programs.configured.browser.resolved.default;

  # 1x1 transparent PNG used when no player is active so that hyprlock's images
  # have a valid texture at startup and the card fades out when the music ends.
  emptyArt = pkgs.runCommandLocal "hyprlock-empty-art.png" {} ''
    ${pkgs.coreutils}/bin/base64 -d <<'EOF' > "$out"
    iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVQI12NgAAIAAAUAAeImBZsAAAAASUVORK5CYII=
    EOF
  '';

  spotifyIcon = pkgs.runCommandLocal "hyprlock-spotify.svg" {} ''
    cp -L ${pkgs.papirus-icon-theme}/share/icons/Papirus/64x64/apps/spotify-client.svg "$out"
  '';

  renderMedia = pkgs.writers.writePython3 "hyprlock-render-media" {} (
    builtins.readFile ./mpris-hyprlock/render_media.py
  );
in {
  # `mpris-hyprlock --read text|time` prints one Pango-ready cached field: the
  # song (title, artist and album, one per line) or the elapsed time.
  # `--write-cache DIR` recomputes the active player metadata and renders the
  # layers of the media card, a twin of the Spotify notifications, into
  # `$XDG_CACHE_HOME/hyprlock-art/card/{card,cover,badge}.png`. The texts and
  # the progress wave have the colors of the album cover, too.
  mpris-hyprlock = helpers.mkScript {
    name = "mpris-hyprlock";
    runtimeInputs = with pkgs; [coreutils imagemagick playerctl resvg wget];
    text = ''
      # Cheap path for hyprlock labels: just print what the cache service wrote
      if [ "''${1-}" = "--read" ]; then
        exec cat "''${XDG_RUNTIME_DIR:-/tmp}/hyprlock-mpris/''${2-}" 2>/dev/null
      fi

      ART_DIR="''${XDG_CACHE_HOME:-$HOME/.cache}/hyprlock-art"
      CARD_DIR="$ART_DIR/card"
      PALETTE_FILE="$HOME/.theme/hyprlock/current/palette.json"

      write_empty_card() {
        local dir="$1"
        mkdir -p "$ART_DIR" || true
        local prev=""
        prev=$(cat "$dir/.cardkey" 2>/dev/null || true)
        if [[ "$prev" != "EMPTY" || ! -s "$CARD_DIR/card.png" ]]; then
          mkdir -p "$CARD_DIR" || true
          local layer=""
          for layer in card cover badge; do
            if cp "${emptyArt}" "$CARD_DIR/.empty.png"; then
              chmod 644 "$CARD_DIR/.empty.png" || true
              mv -f "$CARD_DIR/.empty.png" "$CARD_DIR/$layer.png" || true
            fi
          done
          printf 'EMPTY\n' > "$dir/.cardkey.tmp"
          mv -f "$dir/.cardkey.tmp" "$dir/.cardkey"
        fi
      }

      clear_cache() {
        local dir="$1"
        mkdir -p "$dir" || true
        chmod 700 "$dir" || true
        write_empty_card "$dir"
        for field in text time progress; do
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

      # Escape XML special chars for Pango. hyprlock shortens what is too wide, the
      # limit is only there for absurdly long texts
      pango_text() {
        local raw="$1"
        raw="''${raw:0:200}"
        raw="''${raw//[[:cntrl:]]/ }"
        raw="''${raw//&/&amp;}"
        raw="''${raw//</&lt;}"
        raw="''${raw//>/&gt;}"
        printf '%s' "$raw"
      }

      fmt_secs() {
        local total="$1"
        if (( total < 0 )); then
          total=0
        fi
        local mins=$((total / 60))
        local secs=$((total % 60))
        printf '%d:%02d' "$mins" "$secs"
      }

      players=$(playerctl -l 2>/dev/null || true)

      if [ -z "$players" ]; then
        if [ "''${1-}" = "--write-cache" ]; then
          clear_cache "''${2-}"
          exit 0
        fi
        exit 1
      fi

      PLAYER=""
      STATUS=""

      for player in $players; do
        status=$(playerctl -p "$player" status 2>/dev/null || true)
        if [ "$status" = "Playing" ]; then
          PLAYER="$player"
          STATUS="$status"
          break
        fi
      done

      if [[ -z "$PLAYER" ]]; then
        for player in $players; do
          status=$(playerctl -p "$player" status 2>/dev/null || true)
          if [ "$status" = "Paused" ]; then
            PLAYER="$player"
            STATUS="$status"
            break
          fi
        done
      fi

      if [[ -z "$PLAYER" ]]; then
        read -r PLAYER <<< "$players"
        STATUS=$(playerctl -p "$PLAYER" status 2>/dev/null || true)
      fi

      get_metadata() {
        playerctl --player="$PLAYER" metadata --format "{{ $1 }}" 2>/dev/null || true
      }

      raw_title=$(get_metadata "xesam:title")
      if [[ -z "$raw_title" ]]; then
        if [ "''${1-}" = "--write-cache" ]; then
          clear_cache "''${2-}"
          exit 0
        fi
        exit 0
      fi

      raw_artist=$(get_metadata "xesam:artist")
      raw_album=$(get_metadata "xesam:album")
      if [[ "$raw_album" == "$raw_title" && -z "$raw_artist" ]]; then
        raw_album=""
      fi

      SOURCE_KEY="music"
      if [[ "$PLAYER" == *"${browser.mprisName}"* ]]; then
        SOURCE_KEY="browser"
      elif [[ "$PLAYER" == *"spotify"* ]]; then
        SOURCE_KEY="spotify"
      elif [[ "$PLAYER" == *"kdeconnect"* ]]; then
        SOURCE_KEY="kdeconnect"
      elif [[ "$PLAYER" == *"mpv"* ]]; then
        SOURCE_KEY="mpv"
      fi

      url=$(get_metadata "mpris:artUrl")
      ART_PATH=""
      if [ -n "$url" ]; then
        if [[ "$url" == file://* ]]; then
          ART_PATH=''${url#file://}
        elif [[ "$url" == http* ]]; then
          url_hash=$(printf '%s' "$url" | sha256sum | cut -d ' ' -f 1)
          mkdir -p "$ART_DIR" || true
          ART_PATH="$ART_DIR/''${url_hash}.jpeg"
          if [ ! -s "$ART_PATH" ]; then
            tmp=$(mktemp "$ART_DIR/.dl.XXXXXX" || true)
            if [[ -n "$tmp" ]] && wget -q --timeout=2 --tries=1 -O "$tmp" "$url" && [ -s "$tmp" ]; then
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

      length_us=$(get_metadata "mpris:length")
      pos_raw=$(playerctl --player="$PLAYER" position 2>/dev/null || true)
      pos_sec=-1
      len_sec=0
      if [[ "$pos_raw" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
        pos_sec=''${pos_raw%%.*}
      fi
      if [[ "$length_us" =~ ^[0-9]+$ ]] && (( length_us > 0 )); then
        len_sec=$((length_us / 1000000))
      fi

      PROGRESS="0.0000"
      TIME_LABEL=""
      PLAYING_INT=0
      if [[ "$STATUS" == "Playing" ]]; then
        PLAYING_INT=1
      fi
      if (( len_sec > 0 && pos_sec >= 0 )); then
        progress_bp=$((pos_sec * 10000 / len_sec))
        if (( progress_bp > 10000 )); then
          progress_bp=10000
        fi
        printf -v PROGRESS '%d.%04d' $((progress_bp / 10000)) $((progress_bp % 10000))
        TIME_LABEL=$(fmt_secs "$pos_sec")
      elif (( len_sec > 0 )); then
        TIME_LABEL=$(fmt_secs "$len_sec")
      elif [[ "$STATUS" != "Playing" ]]; then
        TIME_LABEL="Paused"
      fi

      if [ "''${1-}" = "--write-cache" ]; then
        dir="''${2-}"
        mkdir -p "$dir" "$ART_DIR"
        chmod 700 "$dir"

        pal_sig=""
        if [ -r "$PALETTE_FILE" ]; then
          pal_sig=$(stat -L -c '%Y:%s' "$PALETTE_FILE" 2>/dev/null || true)
        fi
        mode=$(readlink "$HOME/.theme/hyprlock/current" 2>/dev/null || true)
        # The card only depends on renderer, art, source icon, mode and palette
        # (progress wave is rendered live on the GPU by `wavy-progress`).
        card_key="${renderMedia}|$ART_PATH|$SOURCE_KEY|$mode|$pal_sig"
        prev_key=$(cat "$dir/.cardkey" 2>/dev/null || true)
        if [[ "$card_key" != "$prev_key" || ! -s "$CARD_DIR/card.png" ]]; then
          if ${renderMedia} \
            --palette "$PALETTE_FILE" \
            --mode "$mode" \
            --spotify-icon "${spotifyIcon}" \
            --art "$ART_PATH" \
            --source "$SOURCE_KEY" \
            --out "$CARD_DIR"; then
            printf '%s\n' "$card_key" > "$dir/.cardkey.tmp"
            mv -f "$dir/.cardkey.tmp" "$dir/.cardkey"
          fi
        fi

        text_color="" dim_color="" accent_color="" track_color=""
        while read -r key value; do
          case "$key" in
            text) text_color="$value" ;;
            dim) dim_color="$value" ;;
            accent) accent_color="$value" ;;
            track) track_color="$value" ;;
          esac
        done < <(cat "$CARD_DIR/colors" 2>/dev/null || true)
        dim="foreground=\"#''${dim_color:-cbc6bb}\""

        # The sizes are those of the notifications, 15 and 14 px, slightly enlarged
        song="<span font_weight=\"700\" foreground=\"#''${text_color:-e8e2d9}\">$(pango_text "$raw_title")</span>"
        for line in "$raw_artist" "$raw_album"; do
          if [[ -n "$line" ]]; then
            song+=$'\n'"<span font_weight=\"500\" size=\"81%\" $dim>$(pango_text "$line")</span>"
          fi
        done
        time_markup=""
        if [[ -n "$TIME_LABEL" ]]; then
          time_markup="<span font_weight=\"600\" font_features=\"tnum=1\" $dim>$TIME_LABEL</span>"
        fi

        printf '%s\n' "$song" > "$dir/.text.tmp" && mv -f "$dir/.text.tmp" "$dir/text"
        printf '%s\n' "$time_markup" > "$dir/.time.tmp" && mv -f "$dir/.time.tmp" "$dir/time"
        printf '%s %d %d %s %s\n' "$PROGRESS" "$PLAYING_INT" "$len_sec" "$accent_color" "$track_color" > "$dir/.progress.tmp" && mv -f "$dir/.progress.tmp" "$dir/progress"
        exit 0
      fi

      case "''${1-}" in
        --title) printf '%s\n' "$raw_title" ;;
        --artist) printf '%s\n' "$raw_artist" ;;
        --time) printf '%s\n' "$TIME_LABEL" ;;
        --source) printf '%s\n' "$SOURCE_KEY" ;;
        --arturl) printf '%s\n' "$ART_PATH" ;;
        *)
          echo "Usage: $0 --title | --artist | --time | --source | --arturl | --read FIELD | --write-cache DIR | --clear-cache [DIR]" >&2
          exit 1
          ;;
      esac
    '';
  };
}
