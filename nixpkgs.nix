{
  config,
  lib,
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
      (_final: prev: let
        inherit (prev.stdenv.hostPlatform) system;
      in {
        /*
        Own packages / not in nixpkgs
        */

        gitlab-mcp = inputs.gitlab-mcp.packages.${system}.default;
        golazo = inputs.golazo.packages.${system}.default;
        hyprland-which-key = inputs.hyprland-which-key.packages.${system}.default;
        nixos-browser-extension = inputs.browser-extension.packages.${system};

        slack-mcp-server = prev.callPackage ./pkgs/slack-mcp-server.nix {};
        google-workspace-mcp = prev.callPackage ./pkgs/google-workspace-mcp {};
        owly = prev.callPackage ./pkgs/owly.nix {};
        skhd-zig = prev.callPackage ./pkgs/skhd-zig.nix {};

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

        inherit (pkgsMaster) claude-code antigravity-cli;

        /*
        Platform adaptations
        */

        ghostty =
          if isDarwin
          then prev.ghostty-bin
          else prev.ghostty;

        rofi =
          if isDarwin
          then inputs.rofi-darwin.packages.${system}.default
          else prev.rofi;

        menubar-compat =
          if isDarwin
          then inputs.menubar-compat.packages.${system}.default
          else null;

        /*
        Temporary Fixes / Updates
        */

        # awww 0.12.1 never drops a torn-down wallpaper, so every output removal (monitor
        # sleep/replug) leaks one full-resolution wl_shm memfd, ~56 MiB on a 5K screen.
        # Backport of LGFae/awww a6f8bff7f7, unreleased after 0.12.1; delete this and the
        # patch once nixpkgs ships a newer release.
        awww =
          if prev.awww.version == "0.12.1"
          then
            prev.awww.overrideAttrs (oldAttrs: {
              patches = (oldAttrs.patches or []) ++ [./patches/awww-0.12.1-memfd-leak.patch];
            })
          else prev.awww;

        # hyprsunset 0.4.0 sends one global CTM to every output; on HDR outputs
        # Hyprland applies the KMS CTM in ST.2084 PQ space where sRGB-gamma
        # multipliers are ~4x too strong. Add per-output `output-scale <name> <scale>`
        # IPC (upstream hyprwm/hyprsunset#78) so HDR outputs can be scaled without
        # weakening nightlight on SDR outputs.
        hyprsunset =
          if prev.hyprsunset.version == "0.4.0"
          then
            prev.hyprsunset.overrideAttrs (oldAttrs: {
              patches = (oldAttrs.patches or []) ++ [./patches/hyprsunset-0.4.0-per-output-scale.patch];
            })
          else prev.hyprsunset;

        # Hyprland 0.57.2 plugin fixes:
        # - hyprtasking in nixos-26.11 (2026-09-20) still targets Hyprland 0.56; bump to
        #   upstream's 0.57 commit and apply our macOS Tahoe linear styling patch.
        # - hypr-dynamic-cursors in nixos-26.11 (2026-07-21) lacks the 0.57 render context
        #   fix (landed upstream as 2026-10-05).
        hyprlandPlugins =
          prev.hyprlandPlugins
          // {
            hyprtasking = prev.hyprlandPlugins.hyprtasking.overrideAttrs (oldAttrs: {
              version = "0-unstable-2026-12-01";
              src = prev.fetchFromGitHub {
                owner = "raybbian";
                repo = "hyprtasking";
                rev = "ad97f082d661f521f783749c50caad9e2509f9d8";
                hash = "sha256-Wmby6ZVAKaYbJU1m1ADIjKKcPcGl8fYTtaWuNHtaGRw=";
              };
              patches = (oldAttrs.patches or []) ++ [./patches/hyprtasking-macos-tahoe.patch];
            });
            hypr-dynamic-cursors =
              if lib.versionOlder prev.hyprlandPlugins.hypr-dynamic-cursors.version "0-unstable-2026-10-05"
              then
                prev.hyprlandPlugins.hypr-dynamic-cursors.overrideAttrs (_oldAttrs: {
                  version = "0-unstable-2026-10-05";
                  src = prev.fetchFromGitHub {
                    owner = "VirtCode";
                    repo = "hypr-dynamic-cursors";
                    rev = "2a8d0b735328d874a78ca93b2f201649f712a74a";
                    hash = "sha256-PSt/SRtemvsoGYNFJ7YLiXGxT8EJe3AhmGwt5Vt79aA=";
                  };
                })
              else prev.hyprlandPlugins.hypr-dynamic-cursors;
          };

        # Obsidian 1.15.1 ships with Electron 43.8.9 and dereferences `details.frame.origin`
        # unconditionally in its `app://` webRequest.onBeforeRequest hook; under nixos-26.11's
        # Electron 45.4.1 `details.frame` can be undefined at startup, throwing an uncaught
        # TypeError in the main process. Pin to electron_43 until upstream Obsidian moves past 43
        # or guards `details.frame`.
        obsidian =
          if prev.stdenv.hostPlatform.isLinux && prev.obsidian.version == "1.15.1"
          then prev.obsidian.override {electron = prev.electron_43;}
          else prev.obsidian;

        # Fix cursor landing N columns right of target on tmux 3.7+ (schasse/tmux-jump#50)
        tmuxPlugins =
          prev.tmuxPlugins
          // {
            jump = prev.tmuxPlugins.jump.overrideAttrs {
              version = "2026-10-31";
              src = prev.fetchFromGitHub {
                owner = "schasse";
                repo = "tmux-jump";
                rev = "b547c5ec10fc33baa75953479892007e8eca34a0";
                hash = "sha256-ia9AfVa6akDEzZVcESVqwnY3nB1uLbxU1ZlBH1j1/tk=";
              };
            };
          };

        # Drop the "[Default Account] :: " account-name prefix from notification titles
        whatsapp-electron = prev.whatsapp-electron.overrideAttrs (oldAttrs: {
          postPatch =
            (oldAttrs.postPatch or "")
            + ''
              substituteInPlace src/main.js \
                --replace-fail 'title: `[''${this.instances[data.id].name}] :: ''${data.title}`,' 'title: data.title,'
            '';
        });

        /*
        Own Forks
        */

        # Hold-and-enrich notifications, JSON notification queries, GTK 4.24 backdrop blur, DND/muted sound, and execute_command watch fixes
        swaynotificationcenter = prev.swaynotificationcenter.overrideAttrs {
          src = prev.fetchFromGitHub {
            owner = "m4r1vs";
            repo = "SwayNotificationCenter";
            rev = "2ce9822cee2767fccfccd33dd29194f88ae30505";
            hash = "sha256-tjnmyCcJ9CxuoddPsyYT//r+PV0apBcpCBvi/67YqzY=";
          };
        };

        # Add title, add playing animation and fix podcasts not loading
        spotify-player = inputs.spotify-player.packages.${system}.default.override (
          {withSixel = false;}
          // (
            if isDesktop
            then {withAudioBackend = "pulseaudio";}
            else {
              withAudioBackend = "";
              withStreaming = false;
              withDaemon = false;
              withMediaControl = false;
              withNotify = false;
            }
          )
        );

        # Add fn-X and fn-Y shortcuts to resize/move windows
        yabai = prev.yabai.overrideAttrs {
          version = "7.1.25";
          src = prev.fetchFromGitHub {
            owner = "m4r1vs";
            repo = "yabai";
            rev = "6ec767d29d37072c95df942cc1a3da609ffd5f8a";
            hash = "sha256-iR8rhrTSWzT4hRomP4vj3w/TGDQdYOM749V0zZf3Q7k=";
          };
        };
      })

      # hyprlandPlugins.macos-zoom, built against the Hyprland above
      inputs.hyprland-macos-zoom.overlays.default
      (_final: prev: {
        # Hyprland 0.57 moved HL_MODIFIER_* into Input::ModifierMask and stubbed
        # out HyprlandAPI::addDispatcherV2 (always returns false).
        # Drop once github:m4r1vs/hyprland-macos-zoom merges the 0.57 fix.
        hyprlandPlugins =
          prev.hyprlandPlugins
          // {
            macos-zoom = prev.hyprlandPlugins.macos-zoom.overrideAttrs (oldAttrs: {
              patches = (oldAttrs.patches or []) ++ [./patches/hyprland-macos-zoom-0.57.patch];
            });
          };
      })
    ];
  };
}
