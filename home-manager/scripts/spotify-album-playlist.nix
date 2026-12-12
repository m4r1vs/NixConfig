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
    ];
    text = ''
      notify() {
        local urgency="$1" title="$2" body="$3"
        ${scripts.nixos-notify} \
          -i ${../../assets/nix-flake/with-headphones.png} \
          -u "$urgency" \
          -h string:synchronous:spotify-album-playlist \
          -t 4000 \
          -e \
          "$title" \
          "$body"
      }

      # creates a playlist named after the playing album; reports an existing one as success
      if out="$(spotify_player playlist from-album 2>&1)"; then
        notify low "Spotify Album Playlist" "$out"
      else
        notify normal "Spotify Album Playlist Failed" "$out"
        exit 1
      fi
    '';
  };
}
