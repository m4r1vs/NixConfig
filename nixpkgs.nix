{
  config,
  systemArgs,
  inputs,
  ...
}: let
  # Safe inside the overlay: configured.host never depends on pkgs
  inherit (config.configured.host) isDesktop isDarwin;
  pkgsMaster = import inputs.nixpkgs_master {
    inherit (systemArgs) system;
    config.allowUnfree = true;
  };
in {
  nixpkgs = {
    config.allowUnfree = true;
    overlays = [
      (final: prev: let
        inherit (prev.stdenv.hostPlatform) system;
      in {
        /*
        Own packages / not in nixpkgs
        */

        gitlab-mcp = prev.callPackage ./pkgs/gitlab-mcp.nix {
          src = inputs.gitlab-mcp;
        };
        golazo = inputs.golazo.packages.${system}.default;
        hyprland-which-key = inputs.hyprland-which-key.packages.${system}.default;
        nixos-browser-extension = inputs.browser-extension.packages.${system};

        slack-mcp-server = prev.callPackage ./pkgs/slack-mcp-server.nix {};
        google-workspace-mcp = prev.callPackage ./pkgs/google-workspace-mcp {};
        gomarkablestream = prev.callPackage ./pkgs/gomarkablestream.nix {};
        livesync-cli = prev.callPackage ./pkgs/livesync-cli {};
        # Menus of wayland-shell that depend on this configuration
        menus = final.callPackage ./pkgs/menus {shellSrc = inputs.marius-wayland-shell;};
        nix-mascot-icons = prev.callPackage ./pkgs/nix-mascot-icons.nix {};
        nix-mascot-notification-icons = prev.callPackage ./pkgs/nix-mascot-notification-icons.nix {};
        owly = prev.callPackage ./pkgs/owly.nix {};
        skhd-zig = prev.callPackage ./pkgs/skhd-zig.nix {};
        soot-furnace-plymouth-theme = prev.callPackage ./pkgs/plymouth-theme.nix {};
        win32yank = prev.callPackage ./pkgs/win32yank.nix {};
        wl-copy-files = prev.callPackage ./pkgs/wl-copy-files {};

        inherit
          (prev.callPackage ./pkgs/fonts.nix {})
          reforma-fonts
          fcsp-fonts
          apple-color-emoji
          samsung-clock-font
          sf-pro-nerd-font
          ;

        /*
        From master Nixpkgs
        */

        inherit (pkgsMaster) antigravity-cli claude-code claude-agent-acp netbird opencode;

        /*
        Platform adaptations
        */

        ghostty =
          if isDarwin
          then prev.ghostty-bin
          else prev.ghostty;

        darwin-shims =
          if isDarwin
          then inputs.darwin-shims.packages.${system}.default
          else null;

        # Only the commands, for profiles: the app bundle would be copied to
        # the Applications folder next to the signed one (code-signing.nix)
        darwin-shims-cli =
          if isDarwin
          then
            final.runCommand "darwin-shims-cli" {meta.mainProgram = "darwin-shims";} ''
              mkdir -p "$out/bin"
              ln -s ${final.darwin-shims}/bin/* "$out/bin/"
            ''
          else null;

        # What the scripts of macOS call rofi. Linux has wayland-shell
        rofi =
          if isDarwin
          then final.darwin-shims-cli
          else prev.rofi;

        obsidian =
          if isDarwin
          then prev.obsidian
          else prev.callPackage ./pkgs/obsidian {inherit (prev) obsidian;};

        /*
        Temporary Fixes / Updates
        */

        prismlauncher = prev.callPackage ./pkgs/prismlauncher.nix {
          inherit isDarwin;
          inherit (prev) prismlauncher;
        };
        awww = prev.callPackage ./pkgs/awww.nix {
          inherit (prev) awww;
        };
        hyprsunset = prev.callPackage ./pkgs/hyprsunset.nix {
          inherit (prev) hyprsunset;
        };
        hyprlock = prev.callPackage ./pkgs/hyprlock.nix {
          inherit (prev) hyprlock;
        };
        hyprlandPlugins =
          prev.hyprlandPlugins
          // prev.callPackage ./pkgs/hyprland-plugins.nix {
            inherit (prev) hyprlandPlugins;
          };
        tmuxPlugins =
          prev.tmuxPlugins
          // prev.callPackage ./pkgs/tmux-plugins.nix {
            inherit (prev) tmuxPlugins;
          };
        whatsapp-electron = prev.callPackage ./pkgs/whatsapp-electron.nix {
          inherit (prev) whatsapp-electron;
        };
        rofimoji =
          if isDarwin
          then
            prev.callPackage ./pkgs/rofimoji.nix {
              inherit (prev) rofimoji;
              inherit (final) apple-color-emoji;
            }
          else prev.rofimoji;

        /*
        Own Forks
        */

        # Deploys the system that CI built (.comin/<host>) without evaluating it
        inherit (inputs.comin.packages.${system}) comin;
        swaynotificationcenter = prev.callPackage ./pkgs/swaynotificationcenter.nix {
          inherit (prev) swaynotificationcenter;
          inherit (final) nix-mascot-notification-icons;
        };
        spotify-player = prev.callPackage ./pkgs/spotify-player.nix {
          inherit isDesktop;
          spotify-player = inputs.spotify-player.packages.${system}.default;
        };
        yabai = prev.callPackage ./pkgs/yabai.nix {
          inherit (prev) yabai;
        };
      })

      # hyprlandPlugins.macos-zoom, built against the Hyprland above
      inputs.hyprland-macos-zoom.overlays.default
      inputs.hey-computer.overlays.default
      # wayland-shell, for the module and for scripts of downstream hosts
      inputs.marius-wayland-shell.overlays.default
    ];
  };
}
