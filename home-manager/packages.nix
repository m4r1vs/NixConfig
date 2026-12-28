{
  lib,
  pkgs,
  inputs,
  scripts,
  host,
  ...
}: let
  inherit (host) isDarwin isDesktop isGraphical isWSL isX86;
in {
  # Drop packages not built for this platform (e.g. slack on aarch64 virtnix)
  home.packages = with pkgs;
    lib.filter (lib.meta.availableOn stdenv.hostPlatform) ([
        # Install on every system:
        (writeShellScriptBin "rebuild" ''exec ${scripts.rebuild} "$@"'')
      ]
      ++ lib.optionals host.isDev [
        # Install on dev machines (desktops, macOS, WSL):
        (writeShellScriptBin "ls-git" ''exec ${scripts.ls-git} "$@"'')
        pastel # manipulate colors and palettes
        tlrc # Simplified manpages
        age # file encryption (used with agenix)
        inputs.agenix.packages.${stdenv.hostPlatform.system}.default
        (writeShellScriptBin "brightsky" ''exec ${scripts.brightsky} "$@"'')
        (writeShellScriptBin "nixner-ctl" ''exec ${scripts.nixner-ctl} "$@"'')
        (writeShellScriptBin "transit" ''exec ${scripts.transit} "$@"'')
        astroterm # show stars in terminal
        gh # GitHub CLI
        glab # GitLab CLI
        golazo # show soccer scores in terminal
        kubectl # kubernetes CLI
      ]
      ++ lib.optionals (host.isDev && isGraphical) [
        # Install on dev machines with a GUI (MacOS and NixOS Desktop):
        (writeShellScriptBin "newsboat-ctl" ''exec ${scripts.newsboat-ctl} "$@"'')
        android-tools # adb and fastboot
        d2 # dot alternative (create beautiful graphs)
        dbeaver-bin # database explorer (postgres, mysql, etc.)
      ]
      ++ lib.optionals (host.isDev && isDesktop) [
        # Install on NixOS dev desktops only:
        gaphor # UML and SysML Editor
        slack # Work Communications
      ]
      ++ lib.optionals isGraphical [
        (writeShellScriptBin "auto-upgrade" ''exec ${scripts.auto-upgrade} "$@"'')
      ]
      ++ lib.optionals isWSL [
        # Forward notify-send calls to Windows Toast notifications via nixos-notify
        (writeShellScriptBin "notify-send" ''exec ${scripts.nixos-notify} "$@"'')
      ]
      ++ lib.optionals isDarwin [
        # Install on MacOS only:
        (writeShellScriptBin "open-linear-ticket" ''exec ${scripts.open-linear-ticket} "$@"'')
        (writeShellScriptBin "pick-color" ''exec ${pkgs.darwin-shims}/bin/darwin-shims pick-color'')
        (writeShellScriptBin "random-album-of-the-day" ''exec ${scripts.random-album-of-the-day} "$@"'')
        (writeShellScriptBin "spotify-like" ''exec ${scripts.spotify-like} "$@"'')
        clippy-copy # cli to copy/paste files (used by yazi plugin)
        comma # run programs not installed but in nixpkgs
        tesseract # Enable OCR
      ]
      ++ lib.optionals isGraphical [
        # Install on MacOS and NixOS Desktop
        gcalcli # Google Calendar CLI
        obsidian # notes
        prismlauncher # minecraft mod launcher
        yt-dlp # youtube downloader
        zathura # pdf viewer
      ]
      ++ lib.optionals isDesktop ([
          # Install on NixOS Desktop only
          amberol # fancy mp3 player
          apostrophe # Markdown Viewer
          blender # 3D modeling and animation
          diebahn # deutsche bahn arrivals/departures/delays
          gimp-with-plugins # maxxed out gimp
          gnome-chess # chess
          gnome-clocks # alarms, timers, etc.
          gnome-decoder # qr code generator
          gnome-font-viewer # View Fonts
          gnome-network-displays # airplay, chromecast, miracast
          hyprcursor # hyprcursor-util: create and convert Hyprland cursor themes
          hyprpicker # color picker
          inkscape-with-extensions # maxxed out inkscape
          libnotify # send notifications from terminal
          loupe # Gnome Image Viewer
          nautilus # file browser
          networkmanagerapplet # nm-connection-editor (the tray applet runs from services.network-manager-applet)
          nwg-displays # monitor manager
          pavucontrol # sound manager
          shortwave # Web Radio
          signal-desktop # Signal messenger
          stockfish # chess engine to play against computer
          supertuxkart # Mario Kart Linux
          whatsapp-electron # whatsapp
          wl-copy-files # cli to copy files to Wayland clipboard (used by yazi plugin)
          xdg-utils # xdg-open, etc.
        ]
        ++ lib.optionals host.hasBluetooth [
          overskride # Bluetooth GUI manager (GTK4/Wayland)
        ]
        ++ (
          if isX86
          then [
            # Install on x86 only
            discord # discord
            spotify # spotify
          ]
          else [
            # Install on arm64 only
            legcord # discord alternative
          ]
        )));
}
