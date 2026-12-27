{
  config,
  helpers,
  pkgs,
  systemArgs,
  ...
}: let
  browser = config.home-manager.users.${systemArgs.username}.programs.configured.browser.resolved.default;

  # 1x1 transparent PNG used when no player is active so hyprlock's media image
  # widget has a valid texture at startup and disappears cleanly on idle.
  emptyArt = pkgs.runCommandLocal "hyprlock-empty-art.png" {} ''
    ${pkgs.coreutils}/bin/base64 -d <<'EOF' > "$out"
    iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVQI12NgAAIAAAUAAeImBZsAAAAASUVORK5CYII=
    EOF
  '';

  renderMedia = pkgs.writers.writePython3 "hyprlock-render-media" {} (
    builtins.readFile ./mpris-hyprlock/render_media.py
  );
in {
  # `mpris-hyprlock --read title|artist|time` prints one Pango-ready cached field.
  # `--write-cache DIR` recomputes the active player metadata and renders the
  # SwayNC-twin M3 media card (4-lobe cookie masked album art, circular source
  # badge, wavy progress bar) into `$XDG_CACHE_HOME/hyprlock-art/current`.
  mpris-hyprlock = helpers.mkScript {
    name = "mpris-hyprlock";
    runtimeInputs = with pkgs; [coreutils imagemagick playerctl resvg wget];
    text = ''
      # Cheap path for hyprlock labels: just print what the cache service wrote
      if [ "''${1-}" = "--read" ]; then
        exec cat "''${XDG_RUNTIME_DIR:-/tmp}/hyprlock-mpris/''${2-}" 2>/dev/null
      fi

      ART_DIR="''${XDG_CACHE_HOME:-$HOME/.cache}/hyprlock-art"
      CURRENT_ART="$ART_DIR/current"
      PALETTE_FILE="$HOME/.theme/hyprlock/current/palette.json"

      write_empty_card() {
        local dir="$1"
        mkdir -p "$ART_DIR" || true
        local prev=""
        prev=$(cat "$dir/.cardkey" 2>/dev/null || true)
        if [[ "$prev" != "EMPTY" || ! -s "$CURRENT_ART" ]]; then
          local tmp=""
          tmp=$(mktemp "$ART_DIR/.current.XXXXXX" || true)
          if [[ -n "$tmp" ]] && cp "${emptyArt}" "$tmp" && mv -f "$tmp" "$CURRENT_ART"; then
            printf 'EMPTY\n' > "$dir/.cardkey.tmp"
            mv -f "$dir/.cardkey.tmp" "$dir/.cardkey"
          elif [[ -n "$tmp" ]]; then
            rm -f "$tmp" || true
          fi
        fi
      }

      clear_cache() {
        local dir="$1"
        mkdir -p "$dir" || true
        chmod 700 "$dir" || true
        write_empty_card "$dir"
        for field in title artist time progress length source arturl; do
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

      # Truncate to max chars with ellipsis and escape XML special chars for Pango
      pango_text() {
        local raw="$1" max_len="$2"
        if (( ''${#raw} > max_len )); then
          raw="''${raw:0:$((max_len - 1))}…"
        fi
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
      if [[ -z "$raw_artist" && -n "$raw_album" ]]; then
        raw_artist="$raw_album"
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
        # Card PNG only depends on renderer, art, source icon and palette
        # (progress wave is rendered live on the GPU by `wavy-progress`).
        card_key="${renderMedia}|$ART_PATH|$SOURCE_KEY|$pal_sig"
        prev_key=$(cat "$dir/.cardkey" 2>/dev/null || true)
        if [[ "$card_key" != "$prev_key" || ! -s "$CURRENT_ART" ]]; then
          if PYTHONPATH="${helpers.materialShapesDir}" ${renderMedia} \
            --palette "$PALETTE_FILE" \
            --art "$ART_PATH" \
            --source "$SOURCE_KEY" \
            --out "$CURRENT_ART"; then
            printf '%s\n' "$card_key" > "$dir/.cardkey.tmp"
            mv -f "$dir/.cardkey.tmp" "$dir/.cardkey"
          fi
        fi

        title_markup="<span font_weight=\"700\">$(pango_text "$raw_title" 27)</span>"
        artist_markup=""
        if [[ -n "$raw_artist" ]]; then
          artist_markup="<span font_weight=\"500\">$(pango_text "$raw_artist" 31)</span>"
        fi
        time_markup=""
        if [[ -n "$TIME_LABEL" ]]; then
          time_markup="<span font_weight=\"600\" font_features=\"tnum=1\">$TIME_LABEL</span>"
        fi

        printf '%s\n' "$title_markup" > "$dir/.title.tmp" && mv -f "$dir/.title.tmp" "$dir/title"
        printf '%s\n' "$artist_markup" > "$dir/.artist.tmp" && mv -f "$dir/.artist.tmp" "$dir/artist"
        printf '%s\n' "$time_markup" > "$dir/.time.tmp" && mv -f "$dir/.time.tmp" "$dir/time"
        printf '%s %d %d\n' "$PROGRESS" "$PLAYING_INT" "$len_sec" > "$dir/.progress.tmp" && mv -f "$dir/.progress.tmp" "$dir/progress"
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
