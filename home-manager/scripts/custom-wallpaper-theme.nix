{
  helpers,
  host,
  pkgs,
  lib,
  scripts,
  systemArgs,
  ...
}: let
  # The menu says what failed, and the wallpaper is there also without these colors
  orGoOn = lib.optionalString host.isDesktop " || true";
in {
  # custom-wallpaper-theme NAME: the picture, and the colors that go with it
  custom-wallpaper-theme = helpers.mkScript {
    name = "custom-wallpaper-theme";
    runtimeInputs = [pkgs.coreutils];
    text = ''
      ${lib.optionalString host.isDesktop ''
        # What one sees at once comes first. With --wallpaper or --theme it is only one
        # of the two, for the menu: the next picture does not wait for the last colors
        what=all
        case "''${1:-}" in
          --wallpaper | --theme)
            what=''${1#--}
            shift
            ;;
        esac
        failed=0
        wallpaper="$HOME/Pictures/Wallpapers/''${1:-}"
        if [ "$what" != theme ]; then
          if [ -n "''${1:-}" ] && [ -f "$wallpaper" ]; then
            ln -sfn "$wallpaper" "$HOME/.active_wallpaper.jpg" || failed=1
            ${lib.getExe pkgs.awww} img "$wallpaper" --transition-type none || failed=1
          elif [ "$what" = wallpaper ]; then
            echo "custom-wallpaper-theme: there is no $wallpaper" >&2
            failed=1
          fi
          [ "$what" != wallpaper ] || exit "$failed"
        fi

      ''}case "''${1:-}" in
        New_York_from_Staten_Island.jpg)
          PRIMARY_COLOR_HEX="#E8A88C"
          SECONDARY_COLOR_HEX="#9F8FB5"
          ;;
        Staten_Island_Ferry.jpg)
          PRIMARY_COLOR_HEX="#639190"
          SECONDARY_COLOR_HEX="#DB8C4B"
          ;;
        Hamburger_Fernsehturm.jpg)
          PRIMARY_COLOR_HEX="#A699D0"
          SECONDARY_COLOR_HEX="#FE3700"
          ;;
        Koivu.jpg)
          PRIMARY_COLOR_HEX="#6281AD"
          SECONDARY_COLOR_HEX="#DAC05F"
          ;;
        Usva.jpg)
          PRIMARY_COLOR_HEX="#938622"
          SECONDARY_COLOR_HEX="#BCCCE6"
          ;;
        Bangkok.jpg)
          PRIMARY_COLOR_HEX="#D36568"
          SECONDARY_COLOR_HEX="#DCB56A"
          ;;
        Greenland_from_Plane.jpg)
          PRIMARY_COLOR_HEX="#4e788a";
          SECONDARY_COLOR_HEX="#747982";
          ;;
        Lisboa_Bridge.jpg)
          PRIMARY_COLOR_HEX="#C75940";
          SECONDARY_COLOR_HEX="#DEA58F";
          ;;
        New_York_Garden.jpg)
          PRIMARY_COLOR_HEX="#619362";
          SECONDARY_COLOR_HEX="#518f9c";
          ;;
        New_York_Chinatown.jpg)
          PRIMARY_COLOR_HEX="#BA7720";
          SECONDARY_COLOR_HEX="#CC5868";
          ;;
        Puula.jpg)
          PRIMARY_COLOR_HEX="#7490A5";
          SECONDARY_COLOR_HEX="#FCD58D";
          ;;
        New_York_Subway.jpg)
          PRIMARY_COLOR_HEX="#AB4E40";
          SECONDARY_COLOR_HEX="#A3B3C0";
          ;;
        Scooter_in_Chiang_Mai.jpg)
          PRIMARY_COLOR_HEX="#CE485D";
          SECONDARY_COLOR_HEX="#647555";
          ;;
        Travemünder_Vögel.jpg)
          PRIMARY_COLOR_HEX="#FEE801";
          SECONDARY_COLOR_HEX="#E36C00";
          ;;
        Valkoiset_Puut.jpg)
          PRIMARY_COLOR_HEX="#B2C9E5";
          SECONDARY_COLOR_HEX="#95AECD";
          ;;
        Statue_and_Gull.jpg)
          PRIMARY_COLOR_HEX="#DB9C00";
          SECONDARY_COLOR_HEX="#597492";
          ;;
        Dandelion.jpg)
          PRIMARY_COLOR_HEX="#C38C05";
          SECONDARY_COLOR_HEX="#6B7533";
          ;;
        Alsterschwan.jpg)
          PRIMARY_COLOR_HEX="#7D7D00";
          SECONDARY_COLOR_HEX="#987243";
          ;;
        Auringonlasku_Mökillä.jpg)
          PRIMARY_COLOR_HEX="#E35203";
          SECONDARY_COLOR_HEX="#FF9605";
          ;;
        Graffiti_Bird.jpg)
          PRIMARY_COLOR_HEX="#027180";
          SECONDARY_COLOR_HEX="#A56326";
          ;;
        Hamburger_Hafen.jpg)
          PRIMARY_COLOR_HEX="#ECA245";
          SECONDARY_COLOR_HEX="#67666C";
          ;;
        Scooter_in_Bangkok.jpg)
          PRIMARY_COLOR_HEX="#69A89D";
          SECONDARY_COLOR_HEX="#0997C9";
          ;;
        Sunset_Tree.jpg)
          PRIMARY_COLOR_HEX="#D65D19";
          SECONDARY_COLOR_HEX="#53674D";
          ;;
        Washington_Square_Skater.jpg)
          PRIMARY_COLOR_HEX="#D8D8D8";
          SECONDARY_COLOR_HEX="#7E7E7E";
          ;;
        Weißdorn_Blüte.jpg)
          PRIMARY_COLOR_HEX="#547602";
          SECONDARY_COLOR_HEX="#DFC540";
          ;;
        Boat_and_Windfarm.jpg)
          PRIMARY_COLOR_HEX="#C39E71";
          SECONDARY_COLOR_HEX="#8591A0";
          ;;
        Coney_Island_Apartments.jpg)
          PRIMARY_COLOR_HEX="#4E8E9A";
          SECONDARY_COLOR_HEX="#FE8F1E";
          ;;
        Dreamy_Sailing.jpg)
          PRIMARY_COLOR_HEX="#B98E7E";
          SECONDARY_COLOR_HEX="#937678";
          ;;
        Neon_Pepsi_from_Uber.jpg)
          PRIMARY_COLOR_HEX="#4A8AE4";
          SECONDARY_COLOR_HEX="#A7371B";
          ;;
        New_York_Homes_Birdseyeview.jpg)
          PRIMARY_COLOR_HEX="#CE5D97";
          SECONDARY_COLOR_HEX="#A02F6F";
          ;;
        Alster_Sailing.jpg)
          PRIMARY_COLOR_HEX="#527d96";
          SECONDARY_COLOR_HEX="#fe8f00";
          ;;
        Autumn_Berries.jpg)
          PRIMARY_COLOR_HEX="#d4a453";
          SECONDARY_COLOR_HEX="#f42f24";
          ;;
        Balcony_Fig.jpg)
          PRIMARY_COLOR_HEX="#597805";
          SECONDARY_COLOR_HEX="#d89d3f";
          ;;
        Birch_Trunks.jpg)
          PRIMARY_COLOR_HEX="#81913F"
          SECONDARY_COLOR_HEX="#DB8C4B"
          ;;
        Containers.jpg)
          PRIMARY_COLOR_HEX="#c05200";
          SECONDARY_COLOR_HEX="#a6adfb";
          ;;
        Cows_in_Wedel.jpg)
          PRIMARY_COLOR_HEX="#699443";
          SECONDARY_COLOR_HEX="#c6815f";
          ;;
        Dike_from_Bike.jpg)
          PRIMARY_COLOR_HEX="#c1c18b";
          SECONDARY_COLOR_HEX="#8d917a";
          ;;
        Mühlendamm_Bokeh.jpg)
          PRIMARY_COLOR_HEX="#864a4a";
          SECONDARY_COLOR_HEX="#a297fd";
          ;;
        Elbe_Hadag_Shaky.jpg)
          PRIMARY_COLOR_HEX="#F1B141";
          SECONDARY_COLOR_HEX="#3676E2";
          ;;
        Elbe_Shipwreck.jpg)
          PRIMARY_COLOR_HEX="#E4570E";
          SECONDARY_COLOR_HEX="#94B4E6";
          ;;
        Sunset_Sky.jpg)
          PRIMARY_COLOR_HEX="#9F81A0";
          SECONDARY_COLOR_HEX="#FF5650";
          ;;
        Cambrils_Sunset.jpg)
          PRIMARY_COLOR_HEX="#fd7400";
          SECONDARY_COLOR_HEX="#284360";
          ;;
        Mountains_South_of_Barca.jpg)
          PRIMARY_COLOR_HEX="#96c0e8";
          SECONDARY_COLOR_HEX="#ff990a";
          ;;
        Road_to_Catalonian_Chapel.jpg)
          PRIMARY_COLOR_HEX="#682605";
          SECONDARY_COLOR_HEX="#5b7f14";
          ;;
        Salou_Beachside_Greens.jpg)
          PRIMARY_COLOR_HEX="#9bd801";
          SECONDARY_COLOR_HEX="#a40000";
          ;;
        *)
          PRIMARY_COLOR_HEX="${systemArgs.theme.primaryColor.hex}"
          SECONDARY_COLOR_HEX="${systemArgs.theme.secondaryColor.hex}"
          ;;
      esac

      PRIMARY_COLOR_RGB="$(echo $PRIMARY_COLOR_HEX | ${lib.getExe pkgs.pastel} format rgb)"
      PRIMARY_COLOR_RGB=''${PRIMARY_COLOR_RGB#rgb(}
      PRIMARY_COLOR_RGB=''${PRIMARY_COLOR_RGB%)}

      SECONDARY_COLOR_RGB="$(echo $SECONDARY_COLOR_HEX | ${lib.getExe pkgs.pastel} format rgb)"
      SECONDARY_COLOR_RGB=''${SECONDARY_COLOR_RGB#rgb(}
      SECONDARY_COLOR_RGB=''${SECONDARY_COLOR_RGB%)}

      mkdir -p "$HOME/.theme"
      ${lib.getExe pkgs.jq} -n \
        --arg primary_hex "$PRIMARY_COLOR_HEX" \
        --arg secondary_hex "$SECONDARY_COLOR_HEX" \
        --arg primary_rgb "$PRIMARY_COLOR_RGB" \
        --arg secondary_rgb "$SECONDARY_COLOR_RGB" \
        '{primary_hex: $primary_hex, secondary_hex: $secondary_hex, primary_rgb: $primary_rgb, secondary_rgb: $secondary_rgb}' \
        > "$HOME/.theme/palette.json"

      PRIMARY_RGB_SEMICOLON="''${PRIMARY_COLOR_RGB//, /;}"
      mkdir -p "$HOME/.theme/tmux"
      {
        printf 'set -g @minimal-tmux-bg "%s"\n' "$PRIMARY_COLOR_HEX"
        printf 'set -g @secondary-color "%s"\n' "$SECONDARY_COLOR_HEX"
        printf "set -g @jump-fg-color '%s'\n" "\\e[1m\\e[38;2;''${PRIMARY_RGB_SEMICOLON}m"
      } > "$HOME/.theme/tmux/colors.conf"

      TMUX_TMPDIR="/run/user/$(id -u)"
      export TMUX_TMPDIR
      if ${lib.getExe pkgs.tmux} info &> /dev/null; then
        ${lib.getExe pkgs.tmux} source-file "$HOME/.config/tmux/tmux.conf" || true
        ${lib.getExe pkgs.tmux} refresh-client -S || true
      fi

      OBSIDIAN_APPEARANCE_JSON="$HOME/Documents/${systemArgs.obsidianVault or "Obsidian Vault"}/.obsidian/appearance.json"
      if [ -f "$OBSIDIAN_APPEARANCE_JSON" ]; then
        ${lib.getExe pkgs.jq} --arg accent "$PRIMARY_COLOR_HEX" '.accentColor = $accent' "$OBSIDIAN_APPEARANCE_JSON" > "$OBSIDIAN_APPEARANCE_JSON.tmp" && mv "$OBSIDIAN_APPEARANCE_JSON.tmp" "$OBSIDIAN_APPEARANCE_JSON"${orGoOn}
      fi

      OBSIDIAN_THEME_CSS="$HOME/Documents/${systemArgs.obsidianVault or "Obsidian Vault"}/.obsidian/snippets/theme.css"
      if [ -f "$OBSIDIAN_THEME_CSS" ]; then
        echo "body {--inline-title-color: rgba($SECONDARY_COLOR_RGB,1);--h1-color: rgba($SECONDARY_COLOR_RGB,1);--h2-color:rgba($SECONDARY_COLOR_RGB,0.85);--h2-color:rgba($SECONDARY_COLOR_RGB,0.78);--h3-color:rgba($SECONDARY_COLOR_RGB,0.74);--h4-color:rgba($SECONDARY_COLOR_RGB,0.69);--h5-color:rgba($SECONDARY_COLOR_RGB,0.55);}" > "$OBSIDIAN_THEME_CSS"${orGoOn}
      fi

      ${lib.optionalString host.isDesktop
        /*
        bash
        */
        ''
          ${scripts.material-theme} || true
          if [ -d "''${XDG_RUNTIME_DIR:-/tmp}/hyprlock-mpris" ]; then
            ${scripts.mpris-hyprlock} --write-cache "''${XDG_RUNTIME_DIR:-/tmp}/hyprlock-mpris" >/dev/null 2>&1 || true
          fi
          ${helpers.waybarSignal "SIGUSR2"}
          ${pkgs.swaynotificationcenter}/bin/swaync-client -rs -sw || true

          if command -v rgb-theme >/dev/null 2>&1; then
            rgb-theme sync </dev/null >/dev/null 2>&1 &
          fi
          # The colors are there, but the wallpaper is not
          exit "$failed"
        ''}
    '';
  };
}
