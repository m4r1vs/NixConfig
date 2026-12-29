{
  pkgs,
  scripts,
  helpers,
  lib,
  host,
  ...
}: let
  hcCopy = helpers.heyComputerCopy;
  overview = "Overview — track, album, artist & similar listens (Enter)";
  overviewPrompt = "Give me a concise, music-nerd rundown of the currently playing track and album from the attached context: story/background, artist and scene lineage, notable musical or production details, and 2–3 specific next listens I can play or queue on Spotify.";
in {
  spotify-info = helpers.mkScript {
    name = "spotify-info";
    runtimeInputs =
      [
        pkgs.coreutils
        pkgs.jq
      ]
      ++ lib.optional (!host.isDarwin) pkgs.findutils;
    text = ''
      now_json=$(${scripts.spotify-ctl} now --json 2>/dev/null || printf '{"status":"stopped"}')
      status=$(jq -r '.status // "stopped"' <<<"$now_json")
      track=$(jq -r '.track // ""' <<<"$now_json")
      if [ "$status" = "stopped" ] || [ -z "$track" ]; then
        ${scripts.nixos-notify} \
          -n nix-mascot-confused \
          -u low \
          -h string:synchronous:spotify-info \
          -t 3000 \
          -e \
          "Spotify" \
          "Nothing currently playing."
        exit 0
      fi

      artist=$(jq -r '.artist // ""' <<<"$now_json")
      album=$(jq -r '.album // ""' <<<"$now_json")
      release_date=$(jq -r '.release_date // ""' <<<"$now_json")
      track_number=$(jq -r '.track_number // empty' <<<"$now_json")
      duration_s=$(jq -r '.duration_s // empty' <<<"$now_json")
      progress_s=$(jq -r '.progress_s // empty' <<<"$now_json")
      device_name=$(jq -r '.device_name // ""' <<<"$now_json")
      source_name=$(jq -r '.source // ""' <<<"$now_json")
      spotify_url=$(jq -r '.spotify_url // ""' <<<"$now_json")
      album_url=$(jq -r '.album_url // ""' <<<"$now_json")

      runtime_dir="''${XDG_RUNTIME_DIR:-/tmp}"
      ctx_dir="$runtime_dir/hey-computer-spotify"
      install -d -m 700 "$ctx_dir"
      ${
        if host.isDarwin
        then ''ctx_file="$ctx_dir/now.md"''
        else ''
          # One for each call, as the menu may read it after the next song was asked about
          ctx_file="$ctx_dir/now-$$.md"
          find "$ctx_dir" -maxdepth 1 -type f -name 'now*.md' -mmin +1440 -delete || true
        ''
      }
      {
        printf '# Currently Playing Audio Context\n\n'
        printf -- '- **Status:** %s\n' "$status"
        printf -- '- **Track:** %s\n' "$track"
        [ -z "$artist" ] || printf -- '- **Artist(s):** %s\n' "$artist"
        [ -z "$album" ] || printf -- '- **Album:** %s\n' "$album"
        [ -z "$release_date" ] || printf -- '- **Release date:** %s\n' "$release_date"
        [ -z "$track_number" ] || printf -- '- **Track #:** %s\n' "$track_number"
        if [ -n "$progress_s" ] && [ -n "$duration_s" ]; then
          printf -- '- **Position:** %ss / %ss\n' "$progress_s" "$duration_s"
        fi
        [ -z "$device_name" ] || printf -- '- **Device:** %s\n' "$device_name"
        [ -z "$source_name" ] || printf -- '- **Source:** %s\n' "$source_name"
        [ -z "$spotify_url" ] || printf -- '- **Track URL:** %s\n' "$spotify_url"
        [ -z "$album_url" ] || printf -- '- **Album URL:** %s\n' "$album_url"
      } > "$ctx_file"
      chmod 600 "$ctx_file"

      label="$track"
      if [ -n "$artist" ]; then
        label="$track — $artist"
      fi
      if [ "''${#label}" -gt 48 ]; then
        label="''${label:0:45}…"
      fi

      ${
        if host.isDarwin
        then ''
          exec ${helpers.heyComputerViewer} --ask --attach "$ctx_file" \
            --placeholder "${hcCopy.ask} about ''${label}…" \
            --hint ${lib.escapeShellArg overview} \
            --default ${lib.escapeShellArg overviewPrompt}
        ''
        else ''
          if [ -z "''${WAYLAND_DISPLAY:-}" ] || [ ! -S "$runtime_dir/$WAYLAND_DISPLAY" ]; then
            for sock in "$runtime_dir"/wayland-*; do
              if [ -S "$sock" ]; then
                export WAYLAND_DISPLAY="''${sock##*/}"
                break
              fi
            done
          fi

          HEY_COMPUTER_ATTACH_FILE="''${ctx_file}"$'\n' \
            HEY_COMPUTER_PROMPT_PREFIX="${hcCopy.ask} about ''${track:0:32}…" \
            HEY_COMPUTER_CONTEXT="$label" \
            HEY_COMPUTER_POSE=with-headphones \
            HEY_COMPUTER_DEFAULT_LABEL="Overview" \
            HEY_COMPUTER_DEFAULT_HINT="Track, album, artist and similar listens" \
            HEY_COMPUTER_DEFAULT_PROMPT=${lib.escapeShellArg overviewPrompt} \
            ${scripts.menu} ask
        ''
      }
    '';
  };
}
