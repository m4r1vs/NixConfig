{
  pkgs,
  scripts,
  helpers,
  ...
}: {
  spotify-like = helpers.mkScript {
    name = "spotify-like";
    runtimeInputs = [pkgs.coreutils pkgs.spotify-player pkgs.jq];
    text = ''
      notify() {
        ${scripts.nixos-notify} \
          -i ${../../assets/nix-flake/with-headphones.png} \
          -u "$1" \
          -h string:synchronous:spotify-like \
          -t 3200 \
          -e \
          "$2" \
          "$3"
      }

      fail() {
        notify normal "Could not like on Spotify:" "''${1:-spotify_player failed}"
        exit 1
      }

      err="$(mktemp)"
      trap 'rm -f "$err"' EXIT

      # `like` exits 0 without liking anything when nothing is playing or the
      # item is not a track, so check the playback it acts on first. API and
      # connection errors make spotify_player exit 1 with the reason on stderr.
      if ! playback="$(spotify_player get key playback 2>"$err")"; then
        fail "$(tail -n 1 "$err")"
      fi
      NAME="$(jq -r 'select(.currently_playing_type == "track" and .item.id != null) | .item.name' <<<"$playback" || true)"
      if [ -z "$NAME" ]; then
        fail "No track is playing"
      fi

      if ! spotify_player like >/dev/null 2>"$err"; then
        fail "$(tail -n 1 "$err")"
      fi

      notify low "Liked on  Spotify:" "$NAME"
    '';
  };
}
