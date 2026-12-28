{
  lib,
  config,
  scripts,
  systemArgs,
  pkgs,
  osConfig,
  host,
  ...
}:
with lib; let
  cfg = config.programs.configured.waybar;
  inherit (config.programs.configured.hyprland) maxVolume;
  boost = maxVolume > 100;
  inherit (systemArgs) theme;
  style = mode:
    import ./style.nix {
      inherit lib mode;
      dir = "${config.home.homeDirectory}/.theme/waybar/${mode}";
    };
  hasNetbird = osConfig.services.netbird.enable or false;
  hasHeyComputer = config.programs.configured.hey-computer.enable;
  hasDarwinCaffeinate = osConfig.services.configured.caffeinate.enable or false;
  hasGameMode = config.programs.configured.hyprland.gameMode.enable;
  hasCoolant = cfg.coolantDevice != null;
  sharedModules = optionalAttrs hasNetbird {
    "custom/netbird" = {
      exec = "${scripts.netbird-vpn}";
      format = "{}";
      # Own toggles refresh instantly via SIGRTMIN+10 (or `darwin-shims menubar signal 10`)
      signal = 10;
      interval = 60;
      exec-on-event = false;
      on-click = "${scripts.netbird-vpn} down";
      return-type = "json";
      tooltip = true;
    };
  };
  /*
  Window title rewrites for pages, matched in every installed browser by the
  suffix it appends to the page title, so a host without a browser gets no
  rules for it
  */
  siteTitles = {
    "(.*) - YouTube" = " $1";
    "(.*)YouTube" = " YouTube";
    "Reddit - (.*)" = " $1";
    "(.*) - Reddit" = " $1";
    "(.+) : r/(.+)" = " r/$2";
    "(.*) / X" = "󰕄 $1";
    "(.*) / Twitter" = "󰕄 $1";
    "(.*) - Google Gemini" = "󰫢 $1";
    "Google Gemini" = "󰫢 Gemini";
    "(.*) - Gmail" = "󰊫 $1";
    "Google Calendar - (.*)" = " $1";
    "Google" = " Google Search";
    "(.*) - Google Search" = " $1";
    "Google Maps" = "󰗵 Google Maps";
    "(.*) - Google Maps" = "󰗵 $1";
    "(.*) - Wikipedia" = "󰖬 $1";
    "(.*) - Google Photos" = " Viewing $1";
    "Nerd Fonts - (.*)" = " Nerd Fonts";
    "tagesschau.de - (.*) \\\| tagesschau.de" = " Tagesschau";
    "(.*) \\\| tagesschau.de" = " $1";
    "NDR.de - (.*) \\\| ndr.de" = " Norddeutscher Rundfunk";
    "(?!NDR\.de)(.*) \\\| ndr.de" = " $1";
    "The New York Times - (.*)" = " The New York Times";
    "(.*) - The New York Times" = " $1";
    "DER SPIEGEL \\\| Online-Nachrichten" = " DER SPIEGEL";
    "(.*) - DER SPIEGEL" = " $1";
    "(.*) \\\| (.+) \\\| online ansehen / LiveTV" = "󰟴 $1";
    "Wolfram\\\|Alpha: Computational Intelligence" = "󰧑 Wolfram|Alpha";
    "(.*) - Wolfram\\\|Alpha" = "󰧑 $1";
    "(.*)Instagram" = " Instagram";
    "(.*) Instagram • Messages" = " $1 Messages";
    "ChatGPT" = "󰙓 ChatGPT";
    "Monkeytype \\\| (.*)" = "󰌓 monkey see, monkey type";
    "NixOS Search - (.*)" = " Nix Search: $1";
    "([^/ ]+/[^/ ]+):.*" = " $1";
    "(.*) · (.+) · ([^/ ]+/[^/ ]+)" = " $3 - $2";
    "(.+) · ([^/ ]+/[^/ ]+)" = " $2 - $1";
    "(.*) · GitLab" = " $1";
    "GitLab" = " GitLab";
  };
  browserTitles = foldl' (acc: browser:
    acc
    // mapAttrs' (pattern: nameValuePair "${pattern}${browser.titleSuffix}") siteTitles
    // {"^(.*)${browser.titleSuffix}$" = " $1";}
    // optionalAttrs (browser.name == "zen") {"^(.*) — Little Zen$" = " $1";}) {}
  config.programs.configured.browser.resolved.all;
in {
  options.programs.configured.waybar = {
    enable = mkEnableOption "Wayland Statusbar (or DarwinShims menu bar items on macOS)";
    darwinModules = mkOption {
      type = types.listOf types.str;
      default =
        optional hasHeyComputer "custom/hey-computer"
        ++ optional hasNetbird "custom/netbird"
        ++ optional hasDarwinCaffeinate "custom/caffeinate";
      description = "List of status bar module IDs to render in the macOS menu bar via DarwinShims.";
    };
    darwinExtraSettings = mkOption {
      type = types.attrsOf types.anything;
      default = {};
      description = "Additional or overridden module definitions for the menu bar items on macOS.";
    };
    weatherLocation = mkOption {
      type = types.str;
      default = "Hamburg";
      description = "The place the weather module shows (geocoded via Open-Meteo unless weatherCoordinates is set). Also used by Hyprlock, the Weather desktop entry, and the weather voice command.";
    };
    coolantDevice = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "H150i Pro";
      description = "Optional liquidctl --match device name to display AIO coolant temperature in Waybar's hardware group.";
    };
    weatherCoordinates = mkOption {
      type = types.nullOr (types.submodule {
        options = {
          latitude = mkOption {
            type = types.number;
            description = "Latitude for Open-Meteo weather forecasts.";
          };
          longitude = mkOption {
            type = types.number;
            description = "Longitude for Open-Meteo weather forecasts.";
          };
        };
      });
      default = null;
      description = "Optional explicit coordinates for Open-Meteo, bypassing city-name geocoding.";
    };
    webcamMeetingMode = {
      enable = mkOption {
        type = types.bool;
        default = host.isDev && host.isDesktop;
        description = ''
          Automatically enter meeting mode when a webcam (/dev/video*) opens:
          silences hey-computer speech, optionally enables SwayNC Do-Not-Disturb,
          and boosts a Philips Hue desk light at home, restoring prior state
          once the camera closes.
        '';
      };
      dnd = mkOption {
        type = types.bool;
        default = true;
        description = "Enable SwayNC Do-Not-Disturb while a webcam is active (only when DND was off beforehand).";
      };
      hue = {
        enable = mkOption {
          type = types.bool;
          default = config.programs.configured.openhue.enable;
          description = "Brighten a Philips Hue light while a webcam is active at home.";
        };
        room = mkOption {
          type = types.str;
          default = "Marius' Room";
          description = "Hue room name containing the meeting desk light.";
        };
        light = mkOption {
          type = types.str;
          default = "Desk";
          description = "Hue light name to brighten while a webcam is active at home.";
        };
        brightness = mkOption {
          type = types.ints.between 1 100;
          default = 85;
          description = "Minimum target brightness (1-100) for the Hue desk light during a meeting.";
        };
      };
    };
  };
  config = mkIf cfg.enable (mkMerge [
    (mkIf host.isDarwin {
      programs.configured.waybar.darwinExtraSettings."custom/hey-computer" = mkIf hasHeyComputer (mkDefault {
        exec = "${scripts.waybar-hey-computer} once";
        format = "{}";
        interval = 5;
        signal = 11;
        return-type = "json";
        tooltip = true;
        image = "${pkgs.hey-computer-icons}/share/hey-computer/menubar.svg";
        on-click = "hey-computer-viewer --resume";
        on-click-label = "Open Hey Computer";
        on-click-right = "hey-computer-viewer --ask";
        on-click-right-label = "Ask Computer";
      });
      programs.configured.waybar.darwinExtraSettings."custom/caffeinate" = mkIf hasDarwinCaffeinate (mkDefault {
        exec = "${scripts.caffeinate}";
        format = "{}";
        # Own toggles refresh at once via `darwin-shims menubar signal 8`; the
        # interval only catches a `pmset disablesleep` run by hand
        interval = 60;
        signal = 8;
        return-type = "json";
        tooltip = true;
        sf-symbol = {
          caffeinated = "cup.and.saucer.fill";
          coked-up = "takeoutbag.and.cup.and.straw.fill";
        };
        on-click = "${scripts.caffeinate} toggle";
      });
      # Read by DarwinShims, see darwin-shims.nix
      xdg.configFile."darwin-shims/menubar.json".text = builtins.toJSON (
        sharedModules
        // cfg.darwinExtraSettings
        // {
          modules = cfg.darwinModules;
        }
      );
    })
    (mkIf host.isDesktop {
      # Waybar picks the one for the mode of the system
      home.file = {
        ".config/waybar/style-dark.css".text = (style "dark").css;
        ".config/waybar/style-light.css".text = (style "light").css;
      };

      programs.waybar = {
        package = pkgs.waybar;
        enable = true;
        systemd = {
          enable = true;
          targets = ["hyprland-session.target"];
        };
        settings = {
          mainBar = {
            layer = "top";
            position = "bottom";
            inherit (style "dark") height margin-top;
            exclusive = true;
            passthrough = false;
            gtk-layer-shell = true;
            reload_style_on_change = true;

            modules-left = ["group/os-logo" "group/media-and-volume" "hyprland/window"];
            modules-center = ["group/workspaces-and-privacy"];
            modules-right = ["group/misc" "group/agenda" "group/tray-and-battery"];

            "group/os-logo" = {
              orientation = "horizontal";
              modules = [
                (
                  if hasHeyComputer
                  then "custom/hey-computer"
                  else "custom/os-logo"
                )
              ];
            };

            "group/media-and-volume" = {
              orientation = "horizontal";
              modules = [
                "custom/media"
                "pulseaudio"
              ];
            };

            "group/workspaces-and-privacy" = {
              orientation = "horizontal";
              modules = [
                "hyprland/workspaces"
                "privacy"
                "custom/webcam"
              ];
            };

            "group/misc" = {
              orientation = "horizontal";
              modules =
                optional hasCoolant "custom/coolant"
                ++ optional hasGameMode "custom/gamemode"
                ++ [
                  "cpu"
                  "memory"
                  "disk"
                  "custom/caffeinate"
                ];
            };

            "group/agenda" = {
              orientation = "horizontal";
              modules = ["custom/weather" "custom/gcal"];
            };

            "group/tray-and-battery" = {
              orientation = "horizontal";
              modules =
                optional hasNetbird "custom/netbird"
                ++ ["tray"]
                ++ optional host.hasBluetooth "bluetooth"
                ++ optional host.hasPowerProfiles "custom/powermode"
                ++ [
                  "battery"
                  "custom/notifications"
                  "clock"
                ];
            };

            clock = {
              format = "<span weight='medium'>{:%b %d</span>  <b>%H:%M</b>}";
              interval = 60;
              rotate = 0;
              tooltip-format = "<span>{calendar}</span>";
              calendar = {
                mode = "month";
                mode-mon-col = 3;
                on-scroll = 1;
                iso8601 = true;
                format = {
                  months = "<span color='${theme.primaryColor.hex}'><b>{}</b></span>";
                  weekdays = "<span color='${theme.secondaryColor.hex}'><b>{}</b></span>";
                  today = "<span color='#D14D41'><b>{}</b></span>";
                };
              };
              actions = {
                on-click = "mode";
                on-click-right = "mode";
                on-click-middle = "shift_reset";
                on-scroll-up = "shift_up";
                on-scroll-down = "shift_down";
              };
            };

            cpu = {
              interval = 10;
              format = " {usage}%";
              rotate = 0;
            };

            memory = {
              states = {
                c = 90;
                h = 60;
                m = 30;
              };
              interval = 30;
              format = " {avail:.0f}GiB";
              rotate = 0;
              format-m = " {avail:.0f}GiB";
              format-h = " {avail:.0f}GiB";
              format-c = " {avail:.0f}GiB";
              max-length = 14;
              tooltip = true;
              tooltip-format = " {percentage}%\n {used:.0f}GB/{total:.0f}GB";
            };

            "custom/os-logo" = {
              exec = "echo '  '";
              interval = "once";
              rotate = 0;
              tooltip = false;
              on-click = "${scripts.rofi-launch} search";
              on-click-right = "${scripts.rofi-launch} power";
            };

            "custom/media" = {
              exec = "${scripts.mediaplayer-wrapper}";
              restart-interval = 5;
              format = "{}";
              return-type = "json";
              on-click = "${pkgs.waybar-mpris}/bin/waybar-mpris --send toggle";
              on-click-right = "${pkgs.waybar-mpris}/bin/waybar-mpris --send player-next";
              on-click-middle = "${pkgs.waybar-mpris}/bin/waybar-mpris --send player-prev";
              max-length = 44;
              escape = true;
              tooltip = true;
            };

            "custom/notifications" = {
              tooltip = false;
              format = "{icon}";
              format-icons = {
                notification = "󱅫";
                none = "";
                dnd-notification = "";
                dnd-none = "";
                inhibited-notification = "󰮯";
                inhibited-none = "󰮯";
                dnd-inhibited-notification = "󱝁";
                dnd-inhibited-none = "󱝁";
              };
              return-type = "json";
              exec = "${pkgs.swaynotificationcenter}/bin/swaync-client -swb";
              on-click = "${pkgs.swaynotificationcenter}/bin/swaync-client -t -sw";
              on-click-right = "${pkgs.swaynotificationcenter}/bin/swaync-client -d -sw";
              escape = true;
            };

            "custom/webcam" = {
              return-type = "text";
              # Continuous script (see webcam-privacy); restarted when it exits
              restart-interval = 2;
              escape = true;
              tooltip = false;
              exec = "${scripts.webcam-privacy}";
            };

            "custom/weather" = {
              format = "{}";
              tooltip = true;
              interval = 1800;
              signal = 13;
              exec = "${scripts.weather} waybar";
              on-click = "${lib.getExe pkgs.ghostty} --class=ghostty.weather --wait-after-command=true -e ${pkgs.wthrr}/bin/wthrr";
              on-click-middle = "${scripts.weather} refresh";
              on-click-right = "${pkgs.xdg-utils}/bin/xdg-open https://www.wetteronline.de/regenradar/hamburg";
              exec-on-event = false;
              return-type = "json";
            };

            "custom/netbird" = mkIf hasNetbird sharedModules."custom/netbird";

            "custom/hey-computer" = mkIf hasHeyComputer {
              exec = "${scripts.waybar-hey-computer} watch";
              restart-interval = 2;
              format = "{}";
              rotate = 0;
              return-type = "json";
              tooltip = true;
            };

            "custom/gcal" = {
              exec = "${scripts.waybar-gcal}";
              on-click = "${pkgs.xdg-utils}/bin/xdg-open https://calendar.google.com/calendar/r";
              on-click-right = "rm -f \"\$XDG_RUNTIME_DIR/waybar-gcal/fetched\"; ${pkgs.procps}/bin/pkill -RTMIN+9 -x '\\.?waybar(-wrapped)?'";
              # Rendered every minute from a cache that is refetched every 5 minutes
              interval = 60;
              signal = 9;
              exec-on-event = false;
              max-length = 46;
              format = "{}";
              rotate = 0;
              tooltip = true;
              return-type = "json";
            };

            "custom/caffeinate" = {
              exec = "${scripts.caffeinate}";
              format = "{}";
              # Own toggles refresh instantly via SIGRTMIN+8; the slow interval only
              # catches other apps' inhibitors, which logind has no signal for
              signal = 8;
              interval = 60;
              exec-on-event = false;
              on-click = "${scripts.caffeinate} toggle";
              return-type = "json";
              tooltip = true;
            };

            "custom/powermode" = mkIf host.hasPowerProfiles {
              exec = "${scripts.powermode} waybar";
              format = "{}";
              # Own switches refresh instantly via SIGRTMIN+11; slow poll catches
              # external powerprofilesctl changes
              signal = 11;
              interval = 60;
              exec-on-event = false;
              on-click = "${scripts.rofi-launch} powermode";
              return-type = "json";
              tooltip = true;
            };

            "custom/coolant" = mkIf hasCoolant {
              exec = "${scripts.waybar-coolant} ${lib.escapeShellArg cfg.coolantDevice}";
              interval = 10;
              format = "{}";
              return-type = "json";
              tooltip = true;
            };

            "custom/gamemode" = mkIf hasGameMode {
              exec = "${scripts.game-mode} waybar";
              format = "{}";
              # Refreshed immediately via SIGRTMIN+12 by game-mode
              signal = 12;
              interval = 60;
              exec-on-event = false;
              on-click = "${scripts.game-mode} off";
              return-type = "json";
              tooltip = true;
            };

            "hyprland/workspaces" = {
              rotate = 0;
              all-outputs = false;
              active-only = false;
              on-click = "activate";
              disable-scroll = true;
              on-scroll-up = "${pkgs.hyprland}/bin/hyprctl dispatch 'hl.dsp.focus({ workspace = \"m-1\" })'";
              on-scroll-down = "${pkgs.hyprland}/bin/hyprctl dispatch 'hl.dsp.focus({ workspace = \"m+1\" })'";
              persistent-workspaces = {};
              # By number. Since Hyprland 0.57 a named workspace has no id and ends up
              # on the right; a host that wants it on the left sorts by name instead
              sort-by = "id";
            };

            "hyprland/window" = {
              rotate = 0;
              format = "{title}";
              # Only for windows without a title, style.nix hides it if there are none
              fallback = "Untitled";
              rewrite =
                {
                  "^$" = "";
                  " (.*)" = "  $1";
                  "(.*) - MEETOVO(.*) - Slack" = " $1";
                  "(.*) - Discord" = " $1";
                  "(.*) — 1Password" = "󰌋 $1";
                  "1Password" = "󰌋 Authorize 1Password";
                  "/nix/store/(.+)/(.*)" = "󰊠 $2";
                  "^Ghostty$" = "󰊠 Ghostty";
                  "Yazi: (.*)" = "󰇥 $1";
                  "Volume Control" = " Volume Control";
                  "KDE Connect" = " KDE Connect";
                  "Shortwave" = " Shortwave";
                  "Signal" = "󰭻 Signal";
                  "Steam" = " Steam";
                  "Overskride" = "󰂯 Overskride";
                  "(.*) - Obsidian (.*)" = "󰂺 $1";
                  "WhatsApp Electron :: (.*)" = " $1";
                }
                // browserTitles;
              max-length = 44;
              separate-outputs = true;
              icon = false;
            };

            disk = {
              interval = 30;
              format = "󰋊 {free:i}";
              tooltip = true;
              tooltip-format = "󰋊 {percentage_used}%\n {used:i}/{total:i}";
            };

            pulseaudio = {
              format = "{icon}  {volume}%";
              format-bluetooth = "󰂰  {volume}%";
              rotate = 0;
              format-muted = "";
              format-bluetooth-muted = "󰂲";
              on-click = "${pkgs.pavucontrol}/bin/pavucontrol -t 3";
              on-click-right = "${pkgs.pamixer}/bin/pamixer -t";
              on-scroll-up = "${pkgs.pamixer}/bin/pamixer ${optionalString boost "--allow-boost --set-limit ${toString maxVolume} "}-i 1";
              on-scroll-down = "${pkgs.pamixer}/bin/pamixer ${optionalString boost "--allow-boost "}-d 1";
              tooltip-format = "{icon} {desc} // {volume}%";
              scroll-step = 5;
              format-icons = {
                headphone = "";
                hands-free = "";
                headset = "";
                phone = "";
                portable = "󰓃";
                car = "";
                default = ["" "" ""];
              };
            };

            privacy = {
              icon-size = 10;
              icon-spacing = 5;
              transition-duration = 250;
              modules = [
                {
                  type = "screenshare";
                  tooltip = true;
                  tooltip-icon-size = 24;
                }
                {
                  type = "audio-in";
                  tooltip = true;
                  tooltip-icon-size = 24;
                }
              ];
              ignore = [
                {
                  type = "audio-in";
                  name = "cava";
                }
                {
                  type = "audio-in";
                  name = "hey-computer-wake";
                }
                {
                  type = "audio-in";
                  name = "hey_computer_wake";
                }
                {
                  type = "audio-in";
                  name = "hey_computer_aec.capture";
                }
              ];
            };

            bluetooth = mkIf host.hasBluetooth {
              format = "󰂯";
              format-disabled = "󰂲";
              format-off = "󰂲";
              format-connected = "󰂱";
              format-no-controller = "";
              tooltip-format = "{controller_alias}\t{status}";
              tooltip-format-connected = "{controller_alias}\t{num_connections} connected\n\n{device_enumerate}";
              tooltip-format-enumerate-connected = "{device_alias}";
              tooltip-format-enumerate-connected-battery = "{device_alias}\t{device_battery_percentage}%";
              on-click = "${lib.getExe pkgs.overskride}";
              on-click-right = "${scripts.rofi-launch} bluetooth";
            };

            tray = {
              icon-size = 14;
              rotate = 0;
              spacing = 5;
              icons = {
                "whatsapp" = "whatsapp";
                "KDE Connect Indicator" = "kdeconnect";
                "whatsapp-electron_status_icon_1" = "whatsapp";
                "steam" = "steam";
                "1password" = "1password";
                "1password-panel" = "1password";
                "1password-locked" = "1password";
                "1password-panel-locked" = "1password";
              };
            };

            battery = {
              states = {
                good = 95;
                warning = 30;
                critical = 20;
              };
              format = "{icon} {capacity}%";
              rotate = 0;
              format-charging = " {capacity}%";
              format-plugged = " {capacity}%";
              format-icons = ["󰂎" "󰁺" "󰁻" "󰁼" "󰁽" "󰁾" "󰁿" "󰂀" "󰂁" "󰂂" "󰁹"];
            };
          };
        };
      };

      # Home Manager already sets PartOf/After, KillMode=mixed, and Restart=on-failure.
      systemd.user.services.waybar = {
        Unit = {
          StartLimitIntervalSec = 60;
          StartLimitBurst = 10;
        };
        Service = {
          RestartSec = 2;
        };
      };
    })
  ]);
}
