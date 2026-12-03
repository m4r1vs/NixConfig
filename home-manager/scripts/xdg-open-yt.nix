{
  config,
  helpers,
  pkgs,
  systemArgs,
  ...
}: let
  browser = config.home-manager.users.${systemArgs.username}.programs.configured.browser.resolved.default;
in {
  xdg-open-yt = {player ? "${pkgs.mpv}/bin/mpv"}:
    helpers.mkScript {
      name = "xdg-open-yt";
      runtimeInputs = [pkgs.gnugrep];
      text = ''
        url="''${1:-}"
        # The URL comes from feed authors: refuse anything that could be read as
        # an option, since the browser's launcher may not honour `--`
        case "$url" in
          http://* | https://*) ;;
          *)
            echo "xdg-open-yt: refusing to open a non-http(s) URL: $url" >&2
            exit 1
            ;;
        esac
        if grep -q "youtube.com/watch\|youtu.be" <<<"$url"; then
          ${player} --wayland-app-id=mpv-youtube --ytdl-format="bestvideo[height<=?1080]+bestaudio/best" -- "$url" &>/dev/null &
        else
          ${browser.command} --new-window "$url"
        fi
      '';
    };
}
