{
  host,
  lib,
  config,
  osConfig,
  inputs,
  systemArgs,
  ...
}:
with lib; let
  cfg = config.programs.configured.zen;
  inherit (systemArgs) theme;
  isNvidia = osConfig.configured.nvidia.enable or false;
  useVaapi = host.isDesktop && host.isX86 && !isNvidia;

  mkExtensionSettings = builtins.mapAttrs (_: pluginId: {
    install_url = "https://addons.mozilla.org/firefox/downloads/latest/${pluginId}/latest.xpi";
    installation_mode = "normal_installed";
  });
in {
  imports = [
    inputs.zen-browser.homeModules.beta
  ];

  options.programs.configured.zen = {
    enable = mkEnableOption "Enable the Zen web browser.";
  };

  config = mkIf cfg.enable {
    programs.zen-browser = {
      enable = true;

      # Keep the upstream .app signature intact on macOS so 1Password, Touch ID,
      # iCloud Passwords and Gatekeeper keep working; policies route via
      # targets.darwin.defaults and native messaging via mozilla.firefoxNativeMessagingHosts.
      darwin.packageMode = "signed";

      # xdg.nix owns xdg.mimeApps so text/plain and application/json stay on nvim.desktop
      setAsDefaultBrowser = false;

      policies = {
        DisableAppUpdate = true;
        DisableTelemetry = true;
        DisablePocket = true;
        # 1Password owns credentials
        OfferToSaveLogins = false;
        PasswordManagerEnabled = false;

        ExtensionSettings = mkExtensionSettings {
          "{d634138d-c276-4fc8-924b-40a0ea21d284}" = "1password-x-password-manager";
          "uBlock0@raymondhill.net" = "ublock-origin";
          "{d7742d87-e61d-4b78-b8a1-b469842139fa}" = "vimium-ff";
          "clipper@obsidian.md" = "web-clipper-obsidian";
          "sponsorBlocker@ajay.app" = "sponsorblock";
          "{458160b9-32eb-4f4c-87d1-89ad3bdeb9dc}" = "youtube-anti-translate";
          "addon@darkreader.org" = "darkreader";
          "amptra@keepa.com" = "keepa";
          "sheetkeys@github.com" = "sheetkeys";
          "{e7476172-097c-4b77-b56e-f56a894adca9}" = "minimaltwitter";
        };
      };

      profiles.default = {
        id = 0;
        isDefault = true;

        search = {
          force = true;
          default = "google";
        };

        # Spaces and pins are intentionally left unmanaged here so Firefox/Zen Sync
        # owns them across nixbook and NixOS hosts and they stay editable in Zen's UI.
        # Space routing lives in zen-space-routing.jsonlz4 (independent of zen-sessions).
        spaceRouting = let
          # Synced "Work" space UUID (container 7)
          workSpaceId = "bba78bf6-903a-4f21-83db-47684bee1feb";
        in {
          force = true;
          defaultExternalRoute = "little-window";
          routes = {
            "meetovo-dev" = {
              reference = "meetovo.dev";
              openIn = workSpaceId;
            };
            "meetovo-de" = {
              reference = "meetovo.de";
              openIn = workSpaceId;
            };
            "linear" = {
              reference = "linear.app";
              openIn = workSpaceId;
            };
            "meetovo-local" = {
              reference = "^https?://[^/]+\\.localhost(:|/|$)";
              matchType = "regex";
              openIn = workSpaceId;
            };
          };
        };

        # `modifiers.alt = true` maps to Alt on Linux and Option on macOS.
        # Note: Zen 1.25b / Firefox 161 has no <key> IDs in about:keyboard for
        # next/previous tab (Browser:NextTab / Browser:PrevTab have no <key>).
        keyboardShortcuts = [
          {
            id = "zen-workspace-backward";
            key = "h";
            modifiers.alt = true;
          }
          {
            id = "zen-workspace-forward";
            key = "l";
            modifiers.alt = true;
          }
          {
            id = "zen-split-view-vertical";
            key = "v";
            modifiers.alt = true;
          }
          {
            id = "zen-split-view-horizontal";
            key = "s";
            modifiers.alt = true;
          }
          {
            id = "zen-split-view-unsplit";
            key = "u";
            modifiers.alt = true;
          }
          {
            id = "zen-glance-expand";
            key = "f";
            modifiers.alt = true;
          }
          {
            id = "zen-copy-url";
            key = "y";
            modifiers.alt = true;
          }
          {
            id = "zen-copy-url-markdown";
            key = "y";
            modifiers = {
              alt = true;
              shift = true;
            };
          }
        ];

        settings =
          {
            "zen.window-sync.enabled" = true;
            "zen.workspaces.continue-where-left-off" = true;
            "zen.urlbar.behavior" = "float";
            "signon.rememberSignons" = false;
            "font.default.x-western" = "sans-serif";
            "font.name.sans-serif.x-western" = "Reforma 2018";
            "font.name.serif.x-western" = "Reforma 1969";
            "font.name.monospace.x-western" = "JetBrainsMono Nerd Font Propo";
            "font.default.x-unicode" = "sans-serif";
            "font.name.sans-serif.x-unicode" = "Reforma 2018";
            "font.name.serif.x-unicode" = "Reforma 1969";
            "font.name.monospace.x-unicode" = "JetBrainsMono Nerd Font Propo";
          }
          // optionalAttrs host.isDarwin {
            # Disable the 1x2 sticky stand-in window Zen creates across all Spaces,
            # which steals focus from Finder when switching to empty Spaces.
            "zen.widget.macos.activation-stand-in" = false;
            # Same pref as on Linux; on macOS it also pins the window's
            # NSVisualEffectView to the active state, so the vibrancy blur stays
            # instead of turning opaque grey when the window loses focus.
            "zen.view.grey-out-inactive-windows" = false;
            # Zen hides the native traffic lights behind grey dots until they are
            # hovered, even in the focused window. Without this they follow focus
            # like in every other app.
            "zen.widget.mac.mono-window-controls" = false;
          }
          // optionalAttrs host.isDesktop {
            # Route file pickers through xdg-desktop-portal-termfilechooser (Yazi)
            "widget.use-xdg-desktop-portal.file-picker" = 1;
            "gfx.webrender.all" = true;
            # Transparent window chrome so Hyprland blurs behind the sidebar (matching macOS vibrancy)
            "zen.widget.linux.transparency" = true;
            # Zen repaints #zen-main-app-wrapper with the opaque GTK InactiveCaption
            # color when the window loses focus, replacing the themed translucent tint.
            "zen.view.grey-out-inactive-windows" = false;
          }
          // optionalAttrs useVaapi {
            "media.ffmpeg.vaapi.enabled" = true;
          };

        # Linux has no OS vibrancy backing layer like macOS's NSVisualEffectView,
        # so Zen's default 0.4 alpha tint looks nearly clear (especially in dark mode).
        # Setting --zen-themed-toolbar-bg-transparent supplies the frosted underlay
        # beneath #zen-browser-background while keeping space themes/textures intact.
        userChrome = optionalString host.isDesktop ''
          :root {
            font-family: "SFProDisplay Nerd Font", system-ui, sans-serif;
          }

          #main-window[windowtype="navigator:browser"]:not([popup-window]) {
            --zen-themed-toolbar-bg-transparent: light-dark(
              rgba(${theme.backgroundColorLightRGB}, 0.72),
              rgba(${theme.backgroundColorRGB}, 0.82)
            ) !important;
          }
        '';
      };
    };
  };
}
