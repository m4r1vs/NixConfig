{
  pkgs,
  scripts,
  helpers,
  ...
}: {
  spotify-album-playlist = helpers.mkScript {
    name = "spotify-album-playlist";
    runtimeInputs = [
      pkgs.spotify-player
      pkgs.jq
      pkgs.gnused
      pkgs.gawk
      pkgs.coreutils
    ];
    text = ''
      notify() {
        local urgency="$1" title="$2" body="$3"
        ${scripts.nixos-notify} \
          -i ${../../assets/nix-flake/with-headphones.svg} \
          -u "$urgency" \
          -h string:synchronous:spotify-album-playlist \
          -t 4000 \
          -e \
          "$title" \
          "$body"
      }

      playback_json="$(spotify_player get key playback 2>/dev/null || true)"
      if [ -z "$playback_json" ]; then
        notify low "Spotify" "No Spotify album currently playing."
        exit 0
      fi

      album_id="$(jq -r '.item.album.id // empty' <<<"$playback_json" 2>/dev/null || true)"
      album_name="$(jq -r '.item.album.name // empty' <<<"$playback_json" 2>/dev/null || true)"
      album_artist="$(jq -r '
        ((.item.album.artists // []) | map(.name) | map(select(. != null and . != "")) | join(", ")) as $aa
        | if $aa != "" then $aa
          else ((.item.artists // []) | map(.name) | map(select(. != null and . != "")) | join(", "))
          end
      ' <<<"$playback_json" 2>/dev/null || true)"

      if [ -z "$album_id" ] || [ -z "$album_name" ]; then
        notify low "Spotify" "No Spotify album currently playing."
        exit 0
      fi

      if [ -n "$album_artist" ]; then
        playlist_name="$album_artist — $album_name"
        description="Album playlist created from $album_name by $album_artist"
      else
        playlist_name="$album_name"
        description="Album playlist created from $album_name"
      fi

      playlists="$(spotify_player playlist list 2>/dev/null || true)"
      if [ -n "$playlists" ]; then
        existing_id="$(awk -v target="$playlist_name" '{
          idx = index($0, ": ")
          if (idx > 0 && substr($0, idx + 2) == target) {
            print substr($0, 1, idx - 1)
            exit
          }
        }' <<<"$playlists")"
        if [ -n "$existing_id" ]; then
          notify low "Spotify Playlist Already Exists:" "$playlist_name"
          exit 0
        fi
      fi

      if ! create_out="$(spotify_player playlist new "$playlist_name" "$description" 2>&1)"; then
        notify normal "Spotify Playlist Failed:" "Could not create playlist '$playlist_name'."
        exit 1
      fi

      playlist_id="$(sed -n "s/.*with id '\([^']*\)' was created.*/\1/p; t done; b; :done; q" <<<"$create_out")"

      if [ -z "$playlist_id" ]; then
        playlists="$(spotify_player playlist list 2>/dev/null || true)"
        playlist_id="$(awk -v target="$playlist_name" '{
          idx = index($0, ": ")
          if (idx > 0 && substr($0, idx + 2) == target) {
            print substr($0, 1, idx - 1)
            exit
          }
        }' <<<"$playlists")"
      fi

      if [ -z "$playlist_id" ]; then
        notify normal "Spotify Playlist Failed:" "Could not determine created playlist ID."
        exit 1
      fi

      if ! spotify_player playlist edit --album-id "$album_id" add "$playlist_id" >/dev/null 2>&1; then
        notify normal "Spotify Playlist Failed:" "Created '$playlist_name', but failed to add album tracks."
        exit 1
      fi

      notify low "Created Spotify Playlist:" "$playlist_name"
    '';
  };
}
