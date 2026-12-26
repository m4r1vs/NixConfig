{
  lib,
  config,
  pkgs,
  host,
  scripts,
  osConfig,
  systemArgs,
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
    (mkIf host.isDarwin (let
      hasNetbird = osConfig.services.netbird.enable or false;
      hasHeyComputer = config.programs.configured.hey-computer.enable or false;
      hcCopy =
        (import ../scriptLib.nix {
          inherit pkgs;
          config = osConfig;
        }).heyComputerCopy;
      hasRemarkable = config.programs.configured.remarkable.enable;
      hasCaffeinate = osConfig.services.configured.caffeinate.enable or false;
      hasOpenhue = config.programs.configured.openhue.enable;
      hasGitlab = systemArgs ? gitlab;
      hasObsidian = (systemArgs.obsidianVault or null) != null;
      hasBrowserIntegration = host.isDev && config.programs.configured.browser-integration.enable;
      hasSpotify = config.programs.configured.spotify-player.enable;
      hasYazi = config.programs.configured.yazi.enable;
      toggleYaziScratchpad = pkgs.writeShellScript "toggle-yazi-scratchpad" ''
        ${pkgs.yabai}/bin/yabai -m window --toggle yazi || exec ${pkgs.ghostty}/bin/ghostty --keybind='global:super+enter=unbind' --font-size=14 --title=scratchpad_yazi -e ${pkgs.yazi}/bin/yazi
      '';
      heyComputerIcon = "${pkgs.hey-computer-icons}/share/hey-computer/tile.png";
      darwinEntries =
        optionals hasHeyComputer [
          {
            id = "hey-computer-ask";
            name = hcCopy.ask;
            subtitle = "⌘A";
            keywords = ["hey" "computer" "ask" "assistant" "ai" "prompt"];
            icon = heyComputerIcon;
            exec = ["hey-computer-viewer" "--ask"];
          }
          {
            id = "hey-computer-viewer";
            name = "Open ${hcCopy.app}";
            subtitle = "⌘⌃A";
            keywords = ["hey" "computer" "viewer" "open" "resume" "answer" "assistant" "ai"];
            icon = heyComputerIcon;
            exec = ["hey-computer-viewer" "--resume"];
          }
          {
            id = "hey-computer-history";
            name = hcCopy.conversationsTitle;
            subtitle = "⌘⇧A";
            keywords = ["hey" "computer" "history" "chats" "tasks" "conversations" "recall" "assistant"];
            icon = "clock.arrow.circlepath";
            color = "purple";
            exec = ["${scripts.rofi-launch}" "history"];
          }
          {
            id = "hey-computer-projects";
            name = hcCopy.projectsTitle;
            subtitle = "Browse ${hcCopy.app} projects";
            keywords = ["hey" "computer" "projects" "workspace" "assistant"];
            icon = "folder.badge.gearshape";
            color = "purple";
            exec = ["hey-computer-viewer" "--projects"];
          }
          {
            id = "hey-computer-schedules";
            name = hcCopy.schedulesTitle;
            subtitle = "Inspect, run, pause, or delete schedules";
            keywords = ["hey" "computer" "schedules" "cron" "timers" "reminders" "assistant"];
            icon = "calendar.badge.clock";
            color = "purple";
            exec = ["hey-computer-viewer" "--schedules"];
          }
          {
            id = "hey-computer-dashboard";
            name = "${hcCopy.app} Web Dashboard";
            subtitle = "Connections & devices hub (hc.niveri.dev)";
            keywords = ["hey" "computer" "connections" "devices" "integrations" "dashboard" "brainix"];
            icon = "globe";
            color = "purple";
            exec = ["/usr/bin/open" config.programs.configured.hey-computer.dashboardUrl];
          }
        ]
        ++ optional hasNetbird {
          id = "netbird-toggle";
          name = "Toggle Netbird";
          subtitle = "Work VPN";
          keywords = ["vpn" "netbird" "work" "network" "connect" "disconnect"];
          icon = "network.badge.shield.half.filled";
          color = "orange";
          exec = ["${scripts.netbird-vpn}" "toggle"];
        }
        ++ optionals hasRemarkable [
          {
            id = "send-to-remarkable";
            name = "Send Page to reMarkable";
            subtitle = "Active Tab or URL to PDF";
            keywords = ["remarkable" "browser" "zen" "helium" "web" "article" "pdf" "defuddle" "read" "send" "tablet" "reforma" "eink"];
            icon = "doc.richtext";
            color = "graphite";
            exec = ["${scripts.send-to-remarkable}"];
          }
          {
            id = "rofi-remarkable";
            name = "reMarkable";
            subtitle = "Send Articles, Files & Browse Cloud";
            keywords = ["remarkable" "tablet" "eink" "rmapi" "pdf" "epub" "reading" "send" "pull" "cloud" "notes" "stream" "screen" "share"];
            icon = "book.pages";
            color = "graphite";
            exec = ["${scripts.rofi-launch}" "remarkable"];
          }
        ]
        ++ optional hasGitlab {
          id = "rofi-gitlab";
          name = "Search GitLab MRs";
          subtitle = "⌘⇧G";
          keywords = ["gitlab" "mr" "merge" "request" "git" "meetovo" "review" "work"];
          icon = "arrow.triangle.merge";
          color = "orange";
          exec = ["${scripts.rofi-launch}" "gitlab"];
        }
        ++ optional hasOpenhue {
          id = "manage-lights";
          name = "Manage Lights";
          subtitle = "Philips Hue Rooms & Scenes";
          keywords = ["hue" "philips" "lights" "lamp" "room" "scene" "brightness" "smart" "home" "openhue"];
          icon = "lightbulb.fill";
          color = "yellow";
          exec = ["${scripts.rofi-launch}" "lights"];
        }
        ++ [
          {
            id = "rofi-power";
            name = "Power Menu";
            subtitle = "⌘⇧Q";
            keywords = ["power" "shutdown" "reboot" "restart" "sleep" "suspend" "lock" "screensaver" "system"];
            icon = "power";
            color = "red";
            exec = ["${scripts.rofi-launch}" "power"];
          }
          {
            id = "rofi-cliphist";
            name = "Clipboard History";
            subtitle = "⌘⇧V";
            keywords = ["clipboard" "cliphist" "paste" "copy" "history"];
            icon = "doc.on.clipboard";
            color = "blue";
            exec = ["${scripts.rofi-launch}" "cliphist"];
          }
          {
            id = "rofi-emoji";
            name = "Emoji Picker";
            subtitle = "⌘M";
            keywords = ["emoji" "emojis" "smiley" "unicode" "picker" "rofimoji"];
            icon = "face.smiling";
            color = "yellow";
            exec = ["${scripts.rofi-launch}" "emoji"];
          }
          {
            id = "rofi-calc";
            name = "Wolfram|Alpha Query";
            # `rofi-calculator` gates Computer fallback on `!host.isDarwin`, so macOS keeps ChatGPT fallback.
            subtitle = "Calculator with ChatGPT Fallback";
            keywords = ["calc" "calculator" "math" "wolfram" "alpha" "convert" "units" "question" "ask" "chatgpt"];
            icon = "function";
            color = "orange";
            exec = ["${scripts.rofi-launch}" "calc"];
          }
          {
            id = "rofi-translate";
            name = "Translator";
            subtitle = "Translate Clipboard or Typed Text";
            keywords = ["translate" "translation" "translator" "language" "english" "german" "deutsch" "clipboard"];
            icon = "translate";
            color = "blue";
            exec = ["${scripts.rofi-launch}" "translate"];
          }
        ]
        ++ optional hasObsidian {
          id = "rofi-obsidian";
          name = "Search Obsidian Notes";
          subtitle = "⌘⇧O";
          keywords = ["obsidian" "notes" "vault" "markdown" "knowledge" "search"];
          icon = "note.text";
          color = "indigo";
          exec = ["${scripts.rofi-launch}" "obsidian"];
        }
        ++ [
          {
            id = "rofi-wallpaper";
            name = "Wallpaper Selector";
            subtitle = "⌘⇧W";
            keywords = ["wallpaper" "background" "theme" "desktop" "picture"];
            icon = "photo.on.rectangle.angled";
            color = "cyan";
            exec = ["${scripts.rofi-launch}" "wallpaper"];
          }
        ]
        ++ optional hasBrowserIntegration {
          id = "rofi-pinned-tabs";
          name = "Search Pinned Tabs";
          subtitle = "⌘N";
          keywords = ["zen" "browser" "pins" "pinned" "tabs" "spaces" "essentials" "switcher"];
          icon = "pin.fill";
          color = "teal";
          exec = ["${scripts.rofi-launch}" "pins"];
        }
        ++ [
          {
            id = "rofi-ssh";
            name = "SSH Launcher";
            subtitle = "⌘⇧↩";
            keywords = ["ssh" "server" "remote" "host" "terminal" "connect"];
            icon = "terminal";
            color = "graphite";
            exec = ["${scripts.rofi-launch}" "ssh"];
          }
        ]
        ++ optional host.isDev {
          id = "open-linear-ticket";
          name = "Open Linear Ticket";
          subtitle = "⌘⇧X";
          keywords = ["linear" "ticket" "issue" "meetovo" "clipboard" "open"];
          icon = "ticket";
          color = "indigo";
          exec = ["${scripts.open-linear-ticket}"];
        }
        ++ optionals hasSpotify [
          {
            id = "random-album";
            name = "Random Album of the Day";
            subtitle = "⇧F8";
            keywords = ["music" "album" "bandcamp" "spotify" "random" "daily"];
            icon = "opticaldisc";
            color = "pink";
            exec = ["${scripts.random-album-of-the-day}"];
          }
          {
            id = "spotify-like";
            name = "Like Currently Playing";
            subtitle = "⌘F8";
            keywords = ["spotify" "music" "like" "heart" "favorite" "track" "song"];
            icon = "heart.fill";
            color = "green";
            exec = ["${scripts.spotify-like}"];
          }
        ]
        ++ [
          {
            id = "copy-local-ip";
            name = "Copy local IP";
            subtitle = "Copy active interface IP";
            keywords = ["ip" "address" "network" "local" "lan" "wifi" "copy"];
            icon = "network";
            color = "blue";
            exec = ["${scripts.copy-local-ip}"];
          }
          {
            id = "toggle-darkmode";
            name = "Toggle Darkmode";
            subtitle = "⌘⇧D";
            keywords = ["dark" "light" "theme" "appearance" "mode" "toggle"];
            icon = "circle.lefthalf.filled";
            color = "graphite";
            exec = ["${scripts.custom-dark-light-theme}" "toggle"];
          }
        ]
        ++ optionals hasCaffeinate [
          {
            id = "caffeinate";
            name = "Toggle Caffeination";
            subtitle = "Cannot sleep on coffee";
            keywords = ["caffeinate" "coffee" "awake" "sleep" "idle" "inhibit" "display"];
            icon = "cup.and.saucer.fill";
            color = "brown";
            exec = ["${scripts.caffeinate}" "toggle"];
          }
          {
            id = "coke-up";
            name = "Coke Up";
            subtitle = "Stay awake with the lid closed";
            keywords = ["coke" "cola" "caffeinate" "awake" "sleep" "lid" "clamshell" "pmset" "disablesleep"];
            icon = "takeoutbag.and.cup.and.straw.fill";
            color = "red";
            exec = ["${scripts.coke-up}" "toggle"];
          }
        ]
        ++ optional (systemArgs.hostname == "nixbook") {
          id = "toggle-hdr-reference-mode";
          name = "Toggle HDR Reference Mode";
          subtitle = "Apple XDR ↔ HDR Video (P3-ST 2084)";
          keywords = ["hdr" "xdr" "reference" "mode" "preset" "display" "screen" "color" "p3" "2084" "1600" "nits" "toggle"];
          icon = "display";
          color = "teal";
          exec = ["${scripts.toggle-hdr-reference-mode}"];
        }
        ++ optional hasYazi {
          id = "yazi";
          name = "Yazi";
          subtitle = "⌘E · Terminal File Manager";
          keywords = ["yazi" "files" "file" "manager" "finder" "terminal" "scratchpad"];
          icon = "folder.fill";
          color = "cyan";
          exec = ["${toggleYaziScratchpad}"];
        };
    in {
      home.packages = [
        (pkgs.writeShellScriptBin "rofi-launch" ''exec ${scripts.rofi-launch} "$@"'')
        (pkgs.writeShellScriptBin "toggle-darkmode" ''exec ${scripts.custom-dark-light-theme} toggle "$@"'')
      ];
      # Read by DarwinShims, which also provides `rofi`, see darwin-shims.nix
      xdg.configFile."darwin-shims/launcher.json".text = builtins.toJSON {
        entries = darwinEntries;
      };
    }))
    (mkIf host.isDesktop {
      home = {
        file = let
          darkPlaceholder = "#b5afa7";
          lightPlaceholder = "#121212";
        in {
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
                placeholder-color: ${darkPlaceholder};
              }
              textbox {
                text-color: ${darkPlaceholder};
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
                placeholder-color: ${lightPlaceholder};
              }
              textbox {
                text-color: ${lightPlaceholder};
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
        activation.fixRofiCurrentThemeLink = lib.hm.dag.entryAfter ["writeBoundary"] ''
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
        # Colors and shapes of the views in rofi/views.nix. On every activation, as
        # an update can bring new ones; custom-wallpaper-theme writes them otherwise
        activation.rofiTheme = lib.hm.dag.entryAfter ["writeBoundary" "initTheme"] ''
          run ${scripts.rofi-theme} || true
        '';
      };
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
              vertical-align: 0.5;
              horizontal-align: 0.5;
              highlight: none;
            }

            @import "${config.home.homeDirectory}/.theme/rofi/current.rasi"
          '');
      };
    })
  ]);
}
