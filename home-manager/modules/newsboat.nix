{
  lib,
  pkgs,
  config,
  scripts,
  ...
}:
with lib; let
  cfg = config.programs.configured.newsboat;
in {
  options.programs.configured.newsboat = {
    enable = mkEnableOption "RSS Reader";
    starterUrls = mkOption {
      type = types.nullOr types.lines;
      default = null;
      description = "Optional initial ~/.config/newsboat/urls seeded once via home.activation only if the file does not exist.";
    };
  };
  config = mkIf cfg.enable {
    home.activation.seedNewsboatUrls = mkIf (cfg.starterUrls != null) (
      hm.dag.entryAfter ["writeBoundary"] ''
        urls_file="${config.xdg.configHome}/newsboat/urls"
        if [ ! -e "$urls_file" ]; then
          run install -d -m 755 "${config.xdg.configHome}/newsboat"
          tmp_file="$(mktemp "${config.xdg.configHome}/newsboat/.urls.seed.XXXXXX")"
          cat ${pkgs.writeText "newsboat-starter-urls" cfg.starterUrls} > "$tmp_file"
          chmod 644 "$tmp_file"
          run mv "$tmp_file" "$urls_file"
        fi
      ''
    );
    programs.newsboat = {
      enable = true;
      autoReload = true;
      browser = "${
        scripts.xdg-open-yt {
          player = "${
            if config.programs.mpv.enable
            then config.programs.mpv.finalPackage
            else pkgs.mpv
          }/bin/mpv";
        }
      }";
      extraConfig = ''
        unbind-key ENTER
        unbind-key j
        unbind-key k
        unbind-key J
        unbind-key K

        bind-key j down
        bind-key k up
        bind-key l open
        bind-key h quit
      '';
    };
  };
}
