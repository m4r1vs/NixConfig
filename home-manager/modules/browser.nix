/*
Which browser a host uses, by role rather than by name:

- default: opens links, gets the launcher entries and lives on workspace 1
  (its secondary profile, when enabled, lives on workspace 5)
- side: installed next to the default one and kept on a special workspace (F12),
  or a yabai scratchpad (F3) on macOS

Desktop entries, window rules and scripts read the `resolved` values below
instead of naming a browser, so a host switches with one option.
*/
{
  host,
  lib,
  config,
  osConfig,
  systemArgs,
  ...
}:
with lib; let
  cfg = config.programs.configured.browser;
  isNvidia = osConfig.configured.nvidia.enable or false;
  useVaapi = host.isDesktop && host.isX86 && !isNvidia;
  features =
    [
      "TouchpadOverscrollHistoryNavigation"
      "WaylandWindowDecorations"
    ]
    ++ optionals useVaapi [
      "AcceleratedVideoDecodeLinuxGL"
      "AcceleratedVideoDecodeLinuxZeroCopyGL"
      "AcceleratedVideoEncoder"
      "VaapiIgnoreDriverChecks"
    ];

  /*
  What differs between the configured browsers. `exe` plus `args` is the full
  command line; window classes and MPRIS names match the running programs
  (Helium keeps Chromium's "chrome-" prefix for --app windows and its
  "chromium" MPRIS name; Zen uses a single Firefox-based profile with Spaces
  and Containers instead of Chromium --profile-directory= flags). `titleSuffix`
  is what the browser appends to a page title in its window title. `darwin` is
  the app name yabai reports and the bundle on macOS (see the `darwin` field of
  programs.configured.hyprland.startupApps).
  */
  browsers = {
    zen = {
      name = "zen";
      title = "Zen Browser";
      titleSuffix = " — Zen Browser";
      exe = getExe config.programs.zen-browser.finalPackage;
      args = [];
      windowClass = "zen-beta";
      appClassPrefix = null;
      processName = ".zen-beta-wrapp";
      mprisName = "zen";
      desktopEntry = "zen-beta";
      secondaryDesktopEntry = null;
      supportsProfiles = false;
      darwin = {
        app = "^Zen$";
        bundle = "Zen Browser (Beta).app";
      };
      icons = {
        personal = "zen-browser";
        work = "zen-browser";
      };
    };
    helium = {
      name = "helium";
      title = "Helium";
      titleSuffix = " - Helium";
      # The Helium module bakes the flags into this wrapper
      exe = getExe (config.programs.helium.package.override {inherit (config.programs.helium) flags;});
      args = [];
      windowClass = "helium";
      appClassPrefix = "chrome";
      processName = "helium";
      mprisName = "chromium";
      desktopEntry = "helium";
      secondaryDesktopEntry = "helium-secondary";
      supportsProfiles = true;
      darwin = {
        app = "^Helium$";
        bundle = "/Applications/Helium.app";
      };
      icons = {
        personal = "helium";
        work = "helium";
      };
    };
  };
  names = attrNames browsers;
  withCommand = browser: browser // {command = concatStringsSep " " ([browser.exe] ++ browser.args);};
  resolvedDefault = withCommand browsers.${cfg.default};
  resolvedSide =
    if cfg.side == null || cfg.side == cfg.default
    then null
    else withCommand browsers.${cfg.side};
in {
  options.programs.configured.browser = {
    default = mkOption {
      type = types.enum names;
      default = "zen";
      description = "The browser that opens links, gets the launcher entries and lives on workspace 1.";
    };
    side = mkOption {
      type = types.nullOr (types.enum names);
      default =
        if cfg.default == "zen"
        then "helium"
        else null;
      description = "A second browser kept on a special workspace (F12; a yabai scratchpad on F3 on macOS), or null for none.";
    };
    secondaryProfile = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Whether a Chromium-based default browser gets a second profile with its
        own launcher entry, so work and personal browsing stay apart. Ignored
        for browsers without Chromium-style profile directories (such as Zen).
      '';
    };
    secondaryWorkspace = mkOption {
      type = types.nullOr types.int;
      default = 5;
      description = "The workspace the secondary browser profile opens on, or null to leave it on the default browser's workspace.";
    };
    flags = mkOption {
      type = types.listOf types.str;
      readOnly = true;
      default =
        [
          "--ozone-platform-hint=auto"
          "--enable-features=${concatStringsSep "," features}"
          "--password-store=gnome-libsecret"
        ]
        ++ optionals useVaapi [
          "--enable-gpu-rasterization"
          "--enable-zero-copy"
        ];
      description = "Chromium flags shared by every browser here.";
    };
    installed = mkOption {
      type = types.listOf (types.enum names);
      readOnly = true;
      default = unique ([cfg.default] ++ optional (cfg.side != null) cfg.side);
      description = "The browsers a desktop host installs.";
    };
    resolved = mkOption {
      type = types.raw;
      readOnly = true;
      default = {
        default = resolvedDefault;
        side = resolvedSide;
        all = [resolvedDefault] ++ optional (resolvedSide != null) resolvedSide;
        # The profile directory of each role; one profile serves both without a second one
        workProfile =
          if cfg.secondaryProfile && !systemArgs.useWorkProfileByDefault
          then "Secondary"
          else "Default";
        personalProfile =
          if cfg.secondaryProfile && systemArgs.useWorkProfileByDefault
          then "Secondary"
          else "Default";
      };
      description = "Everything the other modules need to know about the chosen browsers.";
    };
  };
}
