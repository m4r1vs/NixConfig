{
  lib,
  config,
  pkgs,
  host,
  scripts,
  ...
}:
with lib; let
  cfg = config.programs.configured.rofi;
in {
  options.programs.configured.rofi = {
    enable = mkEnableOption "DMENU and DRUN replacement";
  };
  config = mkIf cfg.enable (mkMerge [
    {
      # Wallpapers for the picker (rofi-launch wallpaper), which relinks
      # ~/.active_wallpaper.jpg; hyprlock reads that link
      home.activation.copyWallpapers = lib.hm.dag.entryAfter ["writeBoundary"] ''
        run mkdir -p "$HOME/Pictures/Wallpapers"
        run cp -rn ${../wallpaper}/* "$HOME/Pictures/Wallpapers/" 2>/dev/null || true
        run chmod u+w -R "$HOME/Pictures/Wallpapers" 2>/dev/null || true
        # Link the copy in ~/Pictures, not the store path, so it survives garbage collection
        if [ ! -L "$HOME/.active_wallpaper.jpg" ]; then
          run ln -s "$HOME/Pictures/Wallpapers/Birch_Trunks.jpg" "$HOME/.active_wallpaper.jpg"
        fi
      '';
    }
    (mkIf host.isDarwin {
      home.packages = [
        pkgs.rofi
        (pkgs.writeShellScriptBin "rofi-launch" ''exec ${scripts.rofi-launch} "$@"'')
      ];
    })
    (mkIf host.isDesktop {
      home.file = {
        ".theme/rofi/dark.rasi".text =
          /*
          rasi
          */
          ''
            mainbox {
              background-color: transparent;
            }
            window {
              background-color: rgba(0, 0, 0, 0.38);
            }
            entry {
              text-color: #EFE7DD;
              placeholder-color: #b5afa7;
            }
            element {
              text-color: #EFE7DD;
            }
            element selected {
              background-color: @secondary;
              border-radius: 5px;
            }
          '';
        ".theme/rofi/light.rasi".text =
          /*
          rasi
          */
          ''
            mainbox {
              background-color: transparent;
            }
            window {
              background-color: rgba(245, 230, 204, 0.45);
            }
            entry {
              text-color: #000000;
              placeholder-color: #121212;
            }
            element {
              text-color: #000000;
            }
            element selected {
              background-color: @primary;
              border-radius: 5px;
            }
          '';
      };
      # Heal stale hard-linked store symlinks created by older custom-dark-light-theme (`ln -f`)
      home.activation.fixRofiCurrentThemeLink = lib.hm.dag.entryAfter ["writeBoundary"] ''
        rofi_current="$HOME/.theme/rofi/current.rasi"
        if [ -L "$rofi_current" ]; then
          target="$(readlink "$rofi_current" || true)"
          case "$target" in
            /nix/store/*)
              mode="$(cat "$HOME/.theme/mode" 2>/dev/null || echo dark)"
              case "$mode" in
                light) mode="light" ;;
                *) mode="dark" ;;
              esac
              run ln -sfn "$HOME/.theme/rofi/$mode.rasi" "$rofi_current"
              ;;
          esac
        fi
      '';
      xdg.desktopEntries = {
        rofi = {
          name = "Rofi";
          noDisplay = true;
        };
        rofi-theme-selector = {
          name = "Rofi Theme Selector";
          noDisplay = true;
        };
      };
      programs.rofi = {
        enable = true;
        package = pkgs.rofi;
        settings = {
          terminal = "${pkgs.ghostty}/bin/ghostty";
          display-drun = "";
          display-dmenu = "";
          font = "SFProDisplay Nerd Font Medium 13";
          location = 0;
          icon-theme = "Papirus";
          show-icons = true;
          kb-remove-to-eol = "";
          kb-mode-complete = "";
          kb-move-end = "";
          kb-accept-entry = "Return,KP_Enter";
          kb-remove-char-back = "BackSpace,Shift+BackSpace";
          kb-row-up = ["Control+k" "Alt+k"];
          kb-row-down = ["Control+j" "Alt+j"];
          kb-row-right = ["Control+l" "Alt+l"];
          kb-row-left = ["Control+h" "Alt+h"];
          kb-page-prev = ["Control+y" "Alt+y"];
          kb-page-next = ["Control+e" "Alt+e"];
        };
        theme = toString (pkgs.writeText "style.rasi"
          /*
          rasi
          */
          ''
            @import "${config.home.homeDirectory}/.theme/rofi/colors.rasi"

            * {
              separatorcolor:     transparent;
              border-color:       transparent;
            }

            window {
              background-color: transparent;
              transparency: "real";
              fullscreen: true;
              orientation: vertical;
              padding: 0px;
              children: [ message, mainbox ];
            }

            mainbox {
              expand: true;
              background-color: transparent;
              border-radius: 4px;
              padding: 27.5% 31.5%;
              children: [ inputbar, listview ];
            }

            icon-current-entry {
              background-color: transparent;
              size: 22 px;
              background-color: transparent;
              padding: 11 6 11 14;
              alignment: vertical;
            }

            element {
              background-color: transparent;
              padding: 4 12;
            }

            element-text {
              background-color: transparent;
              text-color: inherit;
              highlight: none;
            }

            element-icon {
              size: 24 px;
              background-color: transparent;
              padding: 0 6 0 0;
              alignment: vertical;
            }

            listview {
              background-color: transparent;
              columns: 1;
              padding: 8 0;
              fixed-height: true;
              fixed-columns: true;
              fixed-lines: true;
              border: 0 10 6 10;
            }

            entry {
              cursor-width: 0;
              blink: false;
              background-color: transparent;
              padding: 10 10 0 0;
              margin: 0 -2 0 0;
            }

            inputbar {
              background-color: transparent;
              padding: 0 0 0 8;
              margin: 0 0 0 0;
              children: [icon-current-entry, entry];
            }

            prompt {
              background-color: transparent;
              enabled: false;
            }

            @import "${config.home.homeDirectory}/.theme/rofi/current.rasi"

            message {
              expand: false;
              background-color: transparent;
              border: 0px;
              border-radius: 0px;
              margin: 0px;
              padding: 48px 16px 0px 16px;
            }

            textbox {
              background-color: transparent;
              text-color: #FFFFFF;
              vertical-align: 0.5;
              horizontal-align: 0.5;
              highlight: none;
            }
          '');
      };
    })
  ]);
}
