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
      (final: prev: let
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
        gomarkablestream = prev.callPackage ./pkgs/gomarkablestream.nix {};
        nix-mascot-icons = prev.callPackage ./pkgs/nix-mascot-icons.nix {};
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

        inherit (pkgsMaster) claude-code claude-agent-acp antigravity-cli;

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

        # On Darwin, wrapQtAppsHook walks the entire PrismLauncher.app bundle, wrapping
        # bundled dylibs/frameworks and crashing bash on framework directory symlinks.
        # Only wrap the launcher binary and expose bin/prismlauncher (NixOS/nixpkgs#591731).
        prismlauncher =
          if isDarwin
          then
            prev.prismlauncher.overrideAttrs (oldAttrs:
              lib.optionalAttrs (lib.hasInfix "wrapQtAppsHook" (oldAttrs.buildCommand or "")) {
                dontWrapQtApps = true;
                buildCommand =
                  lib.replaceStrings ["wrapQtAppsHook"] [
                    ''
                      wrapQtApp "$out/Applications/PrismLauncher.app/Contents/MacOS/prismlauncher"
                      mkdir -p "$out/bin"
                      ln -s "$out/Applications/PrismLauncher.app/Contents/MacOS/prismlauncher" "$out/bin/prismlauncher"
                    ''
                  ]
                  oldAttrs.buildCommand;
              })
          else prev.prismlauncher;

        # Temporary override until opencode >= 2.5.1 (enables Google AI Ultra plan sign-in)
        # lands in nixpkgs_master; once it does, move opencode back into `inherit (pkgsMaster)`.
        opencode =
          if lib.versionOlder pkgsMaster.opencode.version "2.5.1"
          then
            pkgsMaster.opencode.overrideAttrs (finalAttrs: oldAttrs: {
              version = "2.5.1";
              src = pkgsMaster.fetchFromGitHub {
                owner = "anomalyco";
                repo = "opencode";
                tag = "v${finalAttrs.version}";
                hash = "sha256-X+eH+8sXI22E69d5zDWLtISmPag/T/32Q8qt7euEM2c=";
              };
              bunDeps = oldAttrs.bunDeps.overrideAttrs {
                inherit (finalAttrs) version src;
                outputHash = "sha256-JD3M2ZXdpoOSLM6KawcIaSvYvPe0FDRtvhLalgnf3pA=";
              };
            })
          else pkgsMaster.opencode;

        # Temporary override until netbird >= 0.85.0 lands in nixos-unstable (and nixpkgs).
        netbird =
          if lib.versionOlder prev.netbird.version "0.85.0"
          then
            prev.netbird.overrideAttrs (_oldAttrs: {
              version = "0.85.0";
              src = prev.fetchFromGitHub {
                owner = "netbirdio";
                repo = "netbird";
                rev = "v0.85.0";
                hash = "sha256-z5H0NEFbbY1/q02ugpS+MTFsVkVWL/mMr+cypQ3IlEA=";
              };
              vendorHash = "sha256-HooQ/3G0dgKlLw8aBdF4hznLjBC8DxdVw/4HJH8WPIE=";
            })
          else prev.netbird;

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

        # hyprlock renders lock surfaces at physical pixel resolution but reads
        # widget sizes, positions and font_size as raw physical pixels instead of
        # scaling them by the Wayland output scale. Add `general:scale_widgets`
        # so widgets automatically follow each output's live Hyprland display
        # scale (mixed-scale multi-monitor, Dual Mode, hotplug, autologin lock).
        # Applied unconditionally (targeting 0.9.7) so an upstream bump surfaces
        # cleanly instead of silently dropping `general:scale_widgets`.
        hyprlock = prev.hyprlock.overrideAttrs (oldAttrs: {
          patches = (oldAttrs.patches or []) ++ [./patches/hyprlock-0.9.7-scale-widgets.patch];
        });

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

        # Filter out newer Unicode emojis (e.g. Emoji 18.0) that Apple Color Emoji does not ship
        # glyphs for yet, avoiding tofu/question-mark boxes on macOS and pixelated fallback on NixOS.
        rofimoji = prev.rofimoji.overrideAttrs (oldAttrs: {
          postInstall =
            (oldAttrs.postInstall or "")
            + ''
              ${prev.python3}/bin/python3 - \
                "${final.apple-color-emoji}/share/fonts/truetype/AppleColorEmoji.ttf" \
                "$out"/lib/python*/site-packages/picker/data/emojis_*.csv <<'PY'
              import pathlib, struct, sys

              def read_cmap(ttf_path):
                  data = pathlib.Path(ttf_path).read_bytes()
                  num_tables = struct.unpack_from(">H", data, 4)[0]
                  cmap_off = None
                  for i in range(num_tables):
                      tag, _chk, off, _length = struct.unpack_from(">4sIII", data, 12 + i * 16)
                      if tag == b"cmap":
                          cmap_off = off
                          break
                  assert cmap_off is not None, "TTF missing cmap table"
                  _ver, num_sub = struct.unpack_from(">HH", data, cmap_off)
                  cps = set()
                  for i in range(num_sub):
                      _plat, _enc, sub_off = struct.unpack_from(">HHI", data, cmap_off + 4 + i * 8)
                      off = cmap_off + sub_off
                      fmt = struct.unpack_from(">H", data, off)[0]
                      if fmt == 12:
                          num_groups = struct.unpack_from(">I", data, off + 12)[0]
                          for g in range(num_groups):
                              start, end, glyph = struct.unpack_from(">III", data, off + 16 + g * 12)
                              for cp in range(start, end + 1):
                                  if glyph + (cp - start) != 0:
                                      cps.add(cp)
                      elif fmt == 4:
                          seg_count = struct.unpack_from(">H", data, off + 6)[0] // 2
                          end_codes = struct.unpack_from(f">{seg_count}H", data, off + 14)
                          start_codes = struct.unpack_from(f">{seg_count}H", data, off + 16 + 2 * seg_count)
                          id_deltas = struct.unpack_from(f">{seg_count}h", data, off + 16 + 4 * seg_count)
                          id_ro_off = off + 16 + 6 * seg_count
                          id_ros = struct.unpack_from(f">{seg_count}H", data, id_ro_off)
                          for s in range(seg_count):
                              if start_codes[s] == 0xFFFF:
                                  continue
                              for cp in range(start_codes[s], end_codes[s] + 1):
                                  if id_ros[s] == 0:
                                      gid = (cp + id_deltas[s]) & 0xFFFF
                                  else:
                                      addr = id_ro_off + 2 * s + id_ros[s] + 2 * (cp - start_codes[s])
                                      gid = struct.unpack_from(">H", data, addr)[0]
                                      if gid != 0:
                                          gid = (gid + id_deltas[s]) & 0xFFFF
                                  if gid != 0:
                                      cps.add(cp)
                  return cps

              cmap = read_cmap(sys.argv[1])
              assert len(cmap) > 1000, f"Unexpectedly small AppleColorEmoji cmap: {len(cmap)}"
              ignore_cp = {0x200D, 0xFE0F, 0xFE0E, 0x20E3}
              removed = 0
              for csv_arg in sys.argv[2:]:
                  p = pathlib.Path(csv_arg)
                  kept = []
                  for line in p.read_text(encoding="utf-8").splitlines(keepends=True):
                      stripped = line.strip()
                      if stripped and " " in stripped:
                          ch = stripped.split(" ", 1)[0]
                          if any(ord(c) not in ignore_cp and ord(c) not in cmap for c in ch):
                              removed += 1
                              continue
                      kept.append(line)
                  p.write_text("".join(kept), encoding="utf-8")
              print(f"Filtered {removed} unsupported emojis from rofimoji data files")
              PY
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
