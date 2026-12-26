{
  host,
  lib,
  config,
  pkgs,
  scripts,
  systemArgs,
  osConfig,
  ...
}:
with lib; let
  cfg = config.configured.xdg;
  inherit (host) hasPowerProfiles;
  hasFwupd = osConfig.services.fwupd.enable or false;
  hasNetbird = osConfig.services.netbird.enable or false;
  hasHeyComputer = config.programs.configured.hey-computer.enable;
  hcCopy =
    (import ../scriptLib.nix {
      inherit pkgs;
      config = osConfig;
    }).heyComputerCopy;
  browsers = config.programs.configured.browser;
  # Without a second profile the browser's own desktop entry is used as it is
  browser = browsers.resolved.default;
  workBrowserCmd = concatStringsSep " " ([browser.command] ++ optional browser.supportsProfiles "--profile-directory=${browsers.resolved.workProfile}");
  browserMimeTypes = [
    "application/pdf"
    "application/rdf+xml"
    "application/rss+xml"
    "application/xhtml+xml"
    "application/xhtml_xml"
    "application/xml"
    "image/gif"
    "image/jpeg"
    "image/png"
    "image/webp"
    "text/html"
    "text/xml"
    "x-scheme-handler/http"
    "x-scheme-handler/https"
  ];

  /*
  mimeapps.list knows no wildcards, so "every text file" has to be spelled
  out. This derives the per-class defaults from the MIME database xdg-open
  detects types with and installs them as the lowest-priority mimeapps.list
  ($XDG_DATA_DIRS/applications): xdg.mimeApps.defaultApplications below wins.
  */
  mimeClassDefaults =
    pkgs.runCommand "mime-class-defaults" {
      mimeDb = "${pkgs.shared-mime-info}/share/mime";
      swayimgDesktop = "${config.programs.swayimg.package}/share/applications/swayimg.desktop";
      # Derived from text/plain, yet documents to view rather than text to edit
      notText = [
        "application/postscript"
        "application/rtf"
        "application/vnd.oasis.opendocument.graphics-flat-xml"
        "application/vnd.oasis.opendocument.presentation-flat-xml"
        "application/vnd.oasis.opendocument.spreadsheet-flat-xml"
        "application/vnd.oasis.opendocument.text-flat-xml"
        "application/x-abiword"
        "application/x-fictionbook+xml"
        "application/x-font-type1"
      ];
    } ''
      list=$out/share/applications/mimeapps.list
      mkdir -p "$(dirname "$list")"
      {
        echo "[Default Applications]"

        # Music and videos
        awk '/^(audio|video)\// { print $0 "=mpv.desktop" }' "$mimeDb/types"

        # Images and vectors: whatever swayimg says it can open
        sed -n 's/^MimeType=//p' "$swayimgDesktop" | tr ';' '\n' | sed '/^$/d; s/$/=swayimg.desktop/'

        # Text: text/* and everything derived from it (JSON, YAML, XML, scripts, ...)
        awk -v notText="$notText" '
          BEGIN { split(notText, list, " "); for (i in list) skip[list[i]] = 1 }
          # subclasses: "<type> <parent>"
          FNR == NR { children[$2] = children[$2] " " $1; next }
          /^text\// { seen[$0] = 1; queue[++n] = $0 }
          END {
            for (i = 1; i <= n; i++) {
              count = split(children[queue[i]], child, " ")
              for (j = 1; j <= count; j++)
                if (!(child[j] in seen)) { seen[child[j]] = 1; queue[++n] = child[j] }
            }
            for (i = 1; i <= n; i++)
              if (queue[i] ~ /^(text|application)\// && !(queue[i] in skip))
                print queue[i] "=nvim.desktop"
          }
        ' "$mimeDb/subclasses" "$mimeDb/types"
      } > "$list"

      # Fail the build instead of silently losing defaults if the database layout changes
      for expected in text/markdown=nvim.desktop application/json=nvim.desktop image/png=swayimg.desktop audio/mpeg=mpv.desktop; do
        grep -qxF "$expected" "$list" || { echo "mime-class-defaults: missing $expected" >&2; exit 1; }
      done
    '';
in {
  options.configured.xdg = {
    enable = mkEnableOption "Cross-Desktop-Group";
  };
  config = mkIf cfg.enable {
    home.file = {
      ".icons/default".source = "${pkgs.bibata-cursors}/share/icons/Bibata-Modern-Ice";
    };
    home.packages = [mimeClassDefaults pkgs.nix-mascot-icons];
    xdg = {
      configFile = {
        "xdg-desktop-portal-termfilechooser/config".text = ''
          [filechooser]
          cmd=${scripts.term-file-chooser}
          create_help_file=0
          default_dir=$HOME
          open_mode=suggested
          save_mode=suggested
          env=TERMCMD=${pkgs.ghostty}/bin/ghostty
        '';
        "weathercrab/wthrr.ron".text = ''
          (
              address: ${builtins.toJSON config.programs.configured.waybar.weatherLocation},
              language: "en_US",
              forecast: [day, week],
              units: (
                  temperature: celsius,
                  speed: kmh,
                  time: military,
                  precipitation: mm,
              ),
              gui: (
                  border: rounded,
                  color: default,
                  graph: (
                      style: lines(solid),
                      rowspan: double,
                      time_indicator: true,
                  ),
                  greeting: false,
              ),
          )
        '';
      };
      userDirs = {
        enable = true;
        createDirectories = true;
        setSessionVariables = false;
        extraConfig = {
          PROJECTS = "${config.home.homeDirectory}/Projects";
        };
      };
      mimeApps = {
        enable = true;
        # Only what differs from mimeClassDefaults (text: nvim, images:
        # swayimg, audio and video: mpv)
        defaultApplications = {
          "application/pdf" = ["org.pwmt.zathura-pdf-mupdf.desktop"];
          "inode/directory" = ["yazi.desktop"];
          "text/html" = ["${browser.desktopEntry}.desktop"];
          "application/xhtml+xml" = ["${browser.desktopEntry}.desktop"];
          "x-scheme-handler/http" = ["${browser.desktopEntry}.desktop"];
          "x-scheme-handler/https" = ["${browser.desktopEntry}.desktop"];
        };
      };
      desktopEntries =
        {
          yazi = {
            name = "Yazi";
            icon = "duckstation";
            genericName = "Terminal File Manager";
            comment = "Blazing fast terminal file manager written in Rust, based on async I/O";
            terminal = false;
            exec = "${lib.getExe pkgs.ghostty} --class=ghostty.yazi -e ${pkgs.yazi}/bin/yazi %u";
            type = "Application";
            mimeType = ["inode/directory"];
            categories = ["Utility" "Core" "System" "FileTools" "FileManager"];
          };
          fastfetch = {
            name = "About this Computer";
            genericName = "Systeminfo";
            comment = "Fastfetch Information about this Computer";
            icon = "glxinfo";
            exec = "${lib.getExe pkgs.ghostty} --class=ghostty.fastfetch --font-size=12 --wait-after-command=true -e ${pkgs.fastfetch}/bin/fastfetch";
            type = "Application";
            categories = ["Utility" "System" "Settings"];
          };
          hyprland-which-key = lib.mkIf osConfig.programs.hyprland.enable {
            name = "Keyboard Shortcuts and Commands";
            icon = "preferences-desktop-keyboard-shortcuts";
            exec = lib.getExe pkgs.hyprland-which-key;
            type = "Application";
            categories = ["Utility" "System"];
          };
          weather = {
            name = "Weather";
            genericName = "from Open-Meteo";
            comment = "Weather forecast from Open-Meteo";
            icon = "sunflower";
            exec = "${lib.getExe pkgs.ghostty} --class=ghostty.weather --wait-after-command=true -e ${pkgs.wthrr}/bin/wthrr";
            type = "Application";
            categories = ["Utility"];
          };
          golazo = mkIf host.isDev {
            name = "Golazo";
            genericName = "Soccer Scores";
            comment = "Keep track of soccer matches";
            icon = "football";
            exec = "${lib.getExe pkgs.ghostty} --class=ghostty.golazo -e ${pkgs.golazo}/bin/golazo";
            type = "Application";
            categories = ["Utility"];
          };
          screenshot_simple = {
            name = "Take Screenshot";
            genericName = "SUPER+S";
            icon = "gnome-screenshot";
            exec = "${scripts.screenshot}";
            type = "Application";
            categories = ["Utility"];
          };
          screenshot_edit = {
            name = "Take Screenshot and Edit";
            genericName = "SUPER+Shift+S";
            icon = "com.github.phase1geo.annotator";
            exec = "${scripts.screenshot} edit";
            type = "Application";
            categories = ["Utility"];
          };
          ocr_screenshot = {
            name = "Extract Text (OCR)";
            genericName = "SUPER+Ctrl+S";
            icon = "gimagereader";
            exec = "${scripts.ocr-screenshot} sleep-because-rofi";
            type = "Application";
            categories = ["Utility"];
          };
          asciiquarium = {
            name = "Asciiquarium";
            genericName = "Fish.. and more!";
            comment = "Show and Aquarium -- but ASCII";
            icon = "cuttlefish";
            exec = "${lib.getExe pkgs.ghostty} --class=ghostty.asciiquarium -e ${pkgs.asciiquarium-transparent}/bin/asciiquarium -t";
            type = "Application";
            categories = ["Utility"];
          };
          astroterm = mkIf host.isDev {
            name = "Astroterm";
            genericName = "Star Map";
            icon = "kstars";
            exec = "${lib.getExe pkgs.ghostty} --class=ghostty.astroterm -e ${pkgs.astroterm}/bin/astroterm";
            type = "Application";
            categories = ["Utility"];
          };
          darkman = {
            name = "Toggle Darkmode";
            genericName = "Shortcut: Super+Shift+D";
            exec = "${pkgs.darkman}/bin/darkman toggle";
            icon = "com.github.coslyk.MoonPlayer";
            type = "Application";
            noDisplay = false;
            categories = ["Settings"];
          };
          spotify_player = {
            name = "Spotify TUI";
            genericName = "Play Music in the Terminal!";
            exec = "${scripts.spotify-player-launch}";
            icon = "spotify-client";
            type = "Application";
            categories = ["Music" "X-Spotify"];
            noDisplay = true;
          };
          spotify-like = {
            name = "Like Currently Playing";
            genericName = "SUPER+F8";
            comment = "Like the currently playing track on Spotify";
            icon = "spotify-client";
            exec = "${scripts.spotify-like}";
            type = "Application";
            categories = ["Music" "X-Spotify"];
            noDisplay = false;
          };
          spotify-album-playlist = mkIf (config.programs.configured.spotify-player.enable && host.isDev) {
            name = "Create Playlist from Album of current Track";
            genericName = "Spotify";
            comment = "Create a new Spotify playlist containing all tracks from the currently playing track's album";
            icon = "spotify-client";
            exec = "${scripts.spotify-album-playlist}";
            type = "Application";
            categories = ["Music" "X-Spotify"];
            settings = {
              Keywords = "spotify;playlist;album;track;music;create;";
            };
          };
          nvim = {
            name = "NeoVim";
            genericName = "New Improved Vim - Text Editor";
            icon = "vim";
            type = "Application";
            exec = "${scripts.nvim-in-terminal {nvim = "${config.programs.neovim.finalPackage}/bin/nvim";}} %F";
            settings = {
              Keywords = "Text;editor";
            };
            startupNotify = false;
            terminal = false;
            categories = ["Utility" "TextEditor" "Development"];
            mimeType = [
              "text/plain"

              "text/html"
              "text/css"
              "text/javascript"
              "application/javascript"
              "application/typescript"

              "application/json"
              "application/xml"
              "text/xml"
              "text/csv"
              "application/x-yaml"
              "text/yaml"

              "application/x-sh"
              "application/x-shellscript"
              "text/x-shellscript"

              "text/x-python"
              "text/x-csrc"
              "text/x-chdr"
              "text/x-c++src"
              "text/x-java-source"
              "text/x-go"
              "text/x-nix"
              "text/x-rust"
              "text/x-lua"

              "text/x-rst"
              "text/x-tex"
            ];
          };
          blueman = lib.mkIf config.services.blueman-applet.enable {
            name = "Bluetooth";
            genericName = "Blueman";
            icon = "blueman";
            type = "Application";
            categories = ["Settings"];
            noDisplay = true;
          };
          "${systemArgs.hostname}" = {
            name = "Marius' ${systemArgs.hostname}";
            genericName = "${osConfig.system.nixos.distroName} on ${systemArgs.hostname}";
            icon = "nix-mascot-default";
            type = "Application";
            categories = ["Settings"];
            noDisplay = true;
          };
          update = {
            name = "Update System Packages";
            genericName = "Fetch latest from nixpkgs";
            icon = "builder";
            exec = "${lib.getExe pkgs.ghostty} --wait-after-command=true -e ${lib.getExe pkgs.nix} flake update --flake \"${host.flakePath}\"";
            type = "Application";
            categories = ["Utility"];
          };
          rebuild = {
            name = "Rebuild System Configuration";
            comment = "Rebuild NixOS system Config";
            icon = "builder";
            exec = "${lib.getExe pkgs.ghostty} --wait-after-command=true -e ${scripts.rebuild}";
            type = "Application";
            categories = ["Utility"];
          };
          firmware-update-check = mkIf hasFwupd {
            name = "Check for Firmware Updates";
            genericName = "Queries fwupd for LVFS updates";
            comment = "Check whether any device firmware has an update available";
            icon = "fwupd";
            exec = "${scripts.firmware-update-check} verbose";
            type = "Application";
            categories = ["Settings" "System"];
          };
          settings = {
            name = "Open and Edit System Configuration";
            comment = "Edit NixOS system config";
            icon = "mateconf-editor";
            exec = "${lib.getExe pkgs.ghostty} -e nvim \"${host.flakePath}/\"";
            type = "Application";
            categories = ["Utility" "Settings"];
          };
          meetovo-os = mkIf systemArgs.useWorkProfileByDefault {
            name = "Meetovo OS";
            genericName = "os.tools.meetovo.dev";
            comment = "Open Meetovo OS";
            icon = "applications-system";
            exec = "${workBrowserCmd} https://os.tools.meetovo.dev";
            terminal = false;
            type = "Application";
            categories = ["Network" "Office"];
            settings = {
              Keywords = "meetovo;os";
            };
          };
          gitlab = mkIf systemArgs.useWorkProfileByDefault {
            name = "GitLab";
            genericName = "gitlab.meetovo.dev";
            comment = "Open Meetovo GitLab";
            icon = "gitlab";
            exec = "${workBrowserCmd} https://gitlab.tools.meetovo.dev";
            terminal = false;
            type = "Application";
            categories = ["Development" "Network"];
            settings = {
              Keywords = "git;gitlab;meetovo";
            };
          };
          linear = mkIf systemArgs.useWorkProfileByDefault {
            name = "Linear";
            genericName = "linear.app";
            comment = "Open Linear";
            icon = "linear";
            exec = "${workBrowserCmd} https://linear.app";
            terminal = false;
            type = "Application";
            categories = ["Office" "Development"];
            settings = {
              Keywords = "linear;issues;tasks;projects";
            };
          };
          caffeinate = {
            name = "Toggle Caffeination";
            genericName = "Cannot sleep on coffee";
            icon = "io.github.java_decompiler.jd-gui";
            exec = "${scripts.caffeinate} toggle";
            type = "Application";
            categories = ["Utility"];
          };
          toggle-game-mode = mkIf config.programs.configured.hyprland.gameMode.enable {
            name = "Toggle Game Mode";
            genericName = "Low-overhead gaming mode & Steam Big Picture";
            comment = "Toggle Hyprland Game Mode (disables visuals/idle/notifications and boosts performance)";
            icon = "input-gaming";
            exec = "${scripts.game-mode} toggle";
            type = "Application";
            categories = ["Game" "Settings" "Utility"];
            settings = {
              Keywords = "game;gaming;steam;big;picture;controller;xbox;performance;mode;";
            };
          };
          netbird-toggle = mkIf hasNetbird {
            name = "Toggle Netbird";
            genericName = "Work VPN";
            comment = "Connect to or disconnect from the NetBird VPN";
            icon = "network-vpn";
            exec = "${scripts.netbird-vpn} toggle";
            type = "Application";
            categories = ["Network" "Utility"];
          };
          cleartext-wifi = {
            name = "Show Wi-Fi Password";
            genericName = "Will also be copied";
            icon = "wifi-radar";
            exec = "${scripts.cleartext-wifi}";
            type = "Application";
            categories = ["Utility"];
          };
          copy-local-ip = {
            name = "Copy local IP";
            genericName = "Copy this machine's IP address";
            icon = "network-wired";
            exec = "${scripts.copy-local-ip}";
            type = "Application";
            categories = ["Network" "Utility"];
          };
          rofi-ssh = {
            name = "SSH Launcher";
            genericName = "SUPER+Shift+Enter";
            comment = "Launch SSH session via Rofi";
            icon = "network-server";
            exec = "${scripts.rofi-launch} ssh";
            type = "Application";
            categories = ["Network" "Utility"];
          };
          rofi-obsidian = {
            name = "Search Obsidian Notes";
            genericName = "SUPER+Shift+O";
            comment = "Search Obsidian Notes using rofi";
            icon = "obsidian";
            exec = "${scripts.rofi-launch} obsidian";
            type = "Application";
            categories = ["Utility"];
          };
          rofi-pinned-tabs = mkIf (host.isDev && config.programs.configured.browser-integration.enable) {
            name = "Search Pinned Tabs";
            genericName = "SUPER+N";
            comment = "Fuzzy-find pinned and essential tabs across all Zen Spaces";
            icon = browser.icons.personal;
            exec = "${scripts.rofi-launch} pins";
            type = "Application";
            categories = ["Network" "Utility"];
            settings = {
              Keywords = "zen;browser;pins;pinned;tabs;spaces;essentials;switcher;";
            };
          };
          rofi-gitlab = mkIf systemArgs.useWorkProfileByDefault {
            name = "Search GitLab MRs";
            genericName = "SUPER+Shift+G";
            comment = "Search GitLab Merge Requests using rofi";
            icon = "gitlab";
            exec = "${scripts.rofi-launch} gitlab";
            type = "Application";
            categories = ["Utility"];
          };
          rofi-emoji = {
            name = "Emoji Picker";
            genericName = "SUPER+M";
            comment = "Pick and copy emojis";
            icon = "it.mijorus.smile";
            exec = "${scripts.rofi-launch} emoji";
            type = "Application";
            categories = ["Utility"];
          };
          rofi-calc = {
            name =
              if hasHeyComputer
              then "Wolfram|Alpha & ${hcCopy.ai} Calculator"
              else "Wolfram|Alpha Query with ChatGPT Fallback";
            genericName = "SUPER+C";
            comment =
              if hasHeyComputer
              then "Calculator with ${hcCopy.ai} fallback"
              else "Rofi based calculator";
            icon = "wolfram-language";
            exec = "${scripts.rofi-launch} calc";
            type = "Application";
            categories = ["Utility"];
          };
          rofi-wallpaper = {
            name = "Wallpaper Selector";
            genericName = "SUPER+Shift+W";
            comment = "Change desktop wallpaper";
            icon = "background";
            exec = "${scripts.rofi-launch} wallpaper";
            type = "Application";
            categories = ["Settings"];
          };
          rofi-power = {
            name = "Power Menu";
            genericName = "SUPER+Shift+Q";
            comment = "System power options";
            icon = "system-shutdown";
            exec = "${scripts.rofi-launch} power";
            type = "Application";
            categories = ["System"];
          };
          rofi-bluetooth = lib.mkIf config.services.blueman-applet.enable {
            name = "Bluetooth Manager";
            genericName = "SUPER+Shift+B";
            comment = "Manage bluetooth connections";
            icon = "bluetooth";
            exec = "${scripts.rofi-launch} bluetooth";
            type = "Application";
            categories = ["Settings" "Network"];
          };
          manage-galaxy-buds = mkIf config.programs.configured.galaxy-buds.enable {
            name = "Manage Galaxy Buds";
            genericName = "Connect, ANC, EQ & Audio Codec";
            comment = "Quick-connect Galaxy Buds4 Pro, switch audio output/input, and control ANC/EQ via GalaxyBudsClient";
            icon = "audio-headset";
            exec = "${scripts.rofi-launch} buds";
            type = "Application";
            categories = ["AudioVideo" "Audio" "Settings" "Utility"];
            settings = {
              Keywords = "bluetooth;headphones;earbuds;samsung;buds;buds4;audio;connect;disconnect;anc;ambient;eq;galaxy;";
            };
          };
          rofi-cliphist = {
            name = "Clipboard History";
            genericName = "SUPER+Shift+V";
            comment = "Browse clipboard history";
            icon = "xclipboard";
            exec = "${scripts.rofi-launch} cliphist";
            type = "Application";
            categories = ["Utility"];
          };
          random-album = {
            name = "Random Album of the Day";
            genericName = "SHIFT+F8";
            comment = "Query bandcamp for a random daily album to play on Spotify";
            icon = "spotify-client";
            exec = "${scripts.random-album-of-the-day}";
            type = "Application";
            categories = ["Music" "X-Spotify"];
          };
          spotify-info = mkIf hasHeyComputer {
            name = "${hcCopy.ask}: Spotify Info";
            genericName = "SUPER+Shift+F8";
            comment = "${hcCopy.ask} about the currently playing Spotify track, album, or artist";
            icon = "spotify-client";
            exec = "${scripts.spotify-info}";
            type = "Application";
            categories = ["Music" "X-Spotify"];
          };
          rofi-powermode = mkIf hasPowerProfiles {
            name = "Select Performance Mode";
            genericName = "Performance/Auto/Light";
            comment = "Change system power profile";
            icon = "mate-power-manager";
            exec = "${scripts.rofi-launch} powermode";
            type = "Application";
            categories = ["Settings" "System"];
          };
          rofi-nightlight = mkIf config.services.configured.hyprsunset.enable {
            name = "Night Light";
            genericName = "Adjust Color Temperature (Hyprsunset)";
            comment = "Switch solar schedule or pick a custom screen color temperature";
            icon = "redshift";
            exec = "${scripts.rofi-launch} nightlight";
            type = "Application";
            categories = ["Settings"];
            settings = {
              Keywords = "hyprsunset;night;light;sunset;temperature;warm;kelvin;blue;truetone";
            };
          };
          toggle-hdr = mkIf (config.programs.configured.hyprland.enable && host.isDev) {
            name = "Toggle HDR";
            genericName = "Switch LG 27GM950B-B between SDR and HDR";
            comment = "Toggle HDR mode on the external LG 27GM950B-B display";
            icon = "video-display";
            exec = "${scripts.toggle-hdr}";
            type = "Application";
            categories = ["Settings" "Utility"];
            settings = {
              Keywords = "hdr;sdr;display;monitor;lg;color;brightness;ultragear;";
            };
          };
          toggle-p3 = mkIf (config.programs.configured.hyprland.enable && host.isDev) {
            name = "Toggle SDR P3";
            genericName = "Switch LG 27GM950B-B between SDR sRGB and Display P3";
            comment = "Toggle SDR Display P3 color management on the external LG 27GM950B-B display";
            icon = "video-display";
            exec = "${scripts.toggle-p3}";
            type = "Application";
            categories = ["Settings" "Utility"];
            settings = {
              Keywords = "p3;dp3;dcip3;srgb;sdr;gamut;wide;display;monitor;lg;color;ultragear;";
            };
          };
          toggle-orientation = mkIf (config.programs.configured.hyprland.enable && host.isDev) {
            name = "Toggle Display Orientation";
            genericName = "Switch LG 27GM950B-B between horizontal and portrait";
            comment = "Toggle horizontal and portrait orientation on the external LG 27GM950B-B display";
            icon = "video-display";
            exec = "${scripts.toggle-orientation}";
            type = "Application";
            categories = ["Settings" "Utility"];
            settings = {
              Keywords = "rotate;orientation;portrait;landscape;horizontal;vertical;pivot;display;monitor;lg;ultragear;";
            };
          };
          wireless-screen = mkIf config.programs.configured.hyprland.enable {
            name = "Toggle Wireless Screen";
            genericName = "Virtual Display & Network Casting";
            comment = "Create or remove a virtual Hyprland display and launch GNOME Network Displays";
            icon = "video-display";
            exec = "${scripts.wireless-screen}";
            type = "Application";
            categories = ["Settings" "Utility"];
            settings = {
              Keywords = "wireless;screen;display;virtual;cast;miracast;airplay;chromecast;headless;monitor;";
            };
          };
          manage-lights = mkIf config.programs.configured.openhue.enable {
            name = "Manage Lights";
            genericName = "Philips Hue Rooms & Scenes";
            comment = "Control Philips Hue rooms, brightness, all-day schedules, and scenes";
            icon = "gammastep";
            exec = "${scripts.rofi-launch} lights";
            type = "Application";
            categories = ["Settings" "Utility"];
            settings = {
              Keywords = "hue;philips;lights;lamp;room;scene;brightness;smart;home;openhue;";
            };
          };
          rofi-wifi = {
            name = "Wi-Fi Manager";
            genericName = "Manage Wi-Fi networks";
            comment = "Manage Wi-Fi connections";
            icon = "fern-wifi-cracker";
            exec = "${scripts.rofi-launch} wifi";
            type = "Application";
            categories = ["Settings" "Network"];
          };
          rofi-airdrop = mkIf config.programs.configured.airdrop.enable {
            name = "AirDrop";
            comment = "Send and receive files or links with nearby Apple devices via Owly";
            icon = "network-wireless";
            exec = "${scripts.rofi-launch} airdrop";
            type = "Application";
            categories = ["Network" "Utility"];
            settings = {
              Keywords = "airdrop;owly;share;send;receive;apple;mac;iphone;nixbook;awdl;transfer;files;";
            };
          };
          toggle-airdrop-visibility = mkIf config.programs.configured.airdrop.enable {
            name = "Toggle AirDrop Visibility";
            genericName = "Start or stop receiving via AirDrop";
            comment = "Toggle AirDrop receive visibility and restore Wi-Fi when turned off";
            icon = "network-wireless";
            exec = "${scripts.rofi-airdrop} toggle-receive";
            type = "Application";
            categories = ["Network" "Utility"];
            settings = {
              Keywords = "airdrop;visibility;receive;toggle;owly;apple;mac;iphone;nixbook;";
            };
          };
          rofi-remarkable = mkIf config.programs.configured.remarkable.enable {
            name = "reMarkable";
            genericName = "Send Articles, Files & Browse Cloud";
            comment = "Send web pages, PDFs, EPUBs, or Markdown to reMarkable Cloud and pull documents";
            icon = "accessories-ebook-reader";
            exec = "${scripts.rofi-launch} remarkable";
            type = "Application";
            categories = ["Office" "Utility"];
            settings = {
              Keywords = "remarkable;tablet;eink;rmapi;pdf;epub;reading;send;pull;cloud;notes;";
            };
          };
          send-to-remarkable = mkIf config.programs.configured.remarkable.enable {
            name = "Send Page to reMarkable";
            genericName = "Convert Active Browser Tab or URL to Reforma 1969 PDF";
            comment = "Extract the active browser tab (via NixOS Integration) or prompted URL with defuddle, render as Reforma 1969 PDF, and upload to reMarkable Cloud";
            icon = "accessories-ebook-reader";
            exec = "${scripts.send-to-remarkable} %u";
            type = "Application";
            categories = ["Network" "Office" "Utility"];
            settings = {
              Keywords = "remarkable;browser;zen;helium;web;article;pdf;defuddle;read;send;tablet;reforma;eink;";
            };
          };
          rofi-translate = {
            name = "Translator";
            genericName = "SUPER+Shift+T";
            comment = "Translate clipboard or manual text on the fly";
            icon = "gnome-translate";
            exec = "${scripts.rofi-launch} translate";
            type = "Application";
            categories = ["Utility"];
          };
          rofi-ask = mkIf hasHeyComputer {
            name = hcCopy.ask;
            genericName = "SUPER+A";
            comment = hcCopy.ask;
            icon = "hey-computer";
            exec = "${scripts.rofi-launch} ask";
            type = "Application";
            categories = ["Utility"];
            settings = {
              Keywords = "ai;assistant;ask;computer;hey-computer;gemini;prompt;";
            };
          };
          rofi-ask-history = mkIf hasHeyComputer {
            name = hcCopy.conversationsTitle;
            genericName = "SUPER+Shift+A";
            comment = "Browse ${hcCopy.app} conversations and manage active background tasks";
            icon = "gnome-activity-journal";
            exec = "${scripts.rofi-launch} history";
            type = "Application";
            categories = ["Utility"];
            settings = {
              Keywords = "ai;assistant;ask;computer;hey-computer;history;chats;conversations;tasks;recall;";
            };
          };
          rofi-ask-schedules = mkIf hasHeyComputer {
            name = hcCopy.schedulesTitle;
            genericName = "Morning Brief & ${hcCopy.schedules}";
            comment = "Inspect, run, pause, or delete ${hcCopy.app} schedules";
            icon = "gnome-schedule";
            exec = "${scripts.rofi-launch} schedules";
            type = "Application";
            categories = ["Utility" "Settings"];
            settings = {
              Keywords = "ai;assistant;ask;computer;hey-computer;schedule;schedules;morning;brief;digest;cron;reminders;";
            };
          };
          rofi-ask-projects = mkIf hasHeyComputer {
            name = hcCopy.projectsTitle;
            genericName = "Scoped ${hcCopy.projects} & Memory";
            comment = "Browse ${hcCopy.app} projects, open project workspace, or ask in project scope";
            icon = "folder-bookmark";
            exec = "${scripts.rofi-launch} projects";
            type = "Application";
            categories = ["Utility" "Development"];
            settings = {
              Keywords = "ai;assistant;ask;computer;hey-computer;projects;repos;workspace;memory;";
            };
          };
          rofi-ask-coding-history = mkIf hasHeyComputer {
            name = hcCopy.codingTitle;
            genericName = "Claude Code & Antigravity Sessions";
            comment = "Jump into live or recent Claude Code and Antigravity CLI sessions";
            icon = "utilities-terminal";
            exec = "${scripts.rofi-launch} coding-history";
            type = "Application";
            categories = ["Utility" "Development"];
            settings = {
              Keywords = "ai;assistant;ask;computer;hey-computer;coding;claude;agy;antigravity;sessions;tmux;history;agents;";
            };
          };
        }
        // optionalAttrs (browsers.secondaryProfile && browser.supportsProfiles) {
          ${browser.desktopEntry} = {
            name =
              if systemArgs.useWorkProfileByDefault
              then "Work Browser"
              else "Personal Browser";
            exec = ''${scripts.launch-browser-profile} Default %U'';
            icon =
              if systemArgs.useWorkProfileByDefault
              then browser.icons.work
              else browser.icons.personal;
            terminal = false;
            type = "Application";
            categories = ["WebBrowser" "Network"];
            mimeType = browserMimeTypes;
          };
          ${browser.secondaryDesktopEntry} = {
            name =
              if systemArgs.useWorkProfileByDefault
              then "Personal Browser"
              else "Work Browser";
            exec = ''${scripts.launch-browser-profile} Secondary %U'';
            icon =
              if systemArgs.useWorkProfileByDefault
              then browser.icons.personal
              else browser.icons.work;
            terminal = false;
            type = "Application";
            categories = ["WebBrowser" "Network"];
            mimeType = browserMimeTypes;
          };
        };
      portal = {
        enable = true;
        config = {
          common = {
            default = ["gtk"];
            "org.freedesktop.impl.portal.FileChooser" = ["termfilechooser"];
          };
          hyprland = {
            default = ["hyprland" "gtk"];
            "org.freedesktop.impl.portal.FileChooser" = ["termfilechooser"];
          };
        };
        extraPortals = [
          pkgs.xdg-desktop-portal-gtk
          pkgs.xdg-desktop-portal-termfilechooser
        ];
      };
    };
  };
}
