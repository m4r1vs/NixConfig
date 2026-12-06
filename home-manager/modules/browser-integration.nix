{
  config,
  lib,
  pkgs,
  scripts,
  host,
  ...
}: let
  cfg = config.programs.configured.browser-integration;
  ext = pkgs.nixos-browser-extension;
  firefoxAddonId = "nixos-integration@niveri.dev";
  hasHelium = config.programs.configured.helium.enable && !host.isDarwin;

  actionType = lib.types.submodule {
    options = {
      label = lib.mkOption {
        type = lib.types.str;
        description = "Human-readable action label shown in the extension popup.";
      };
      contextLabel = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Optional label shown in browser right-click context menus (defaults to label).";
      };
      description = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = "Short helper text displayed beneath the action label.";
      };
      input = lib.mkOption {
        type = lib.types.enum ["none" "active-tab" "extracted-article" "page-context"];
        default = "none";
        description = "Payload the extension gathers before invoking the action command on stdin.";
      };
      contexts = lib.mkOption {
        type = lib.types.listOf (lib.types.enum ["link" "page" "selection"]);
        default = [];
        description = "Browser right-click menu contexts where this action should appear.";
      };
      showInPopup = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Whether to display this action as a button in the extension popup.";
      };
      notifyTag = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Optional desktop notification synchronous tag shared across progress and result toasts.";
      };
      command = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        description = "Command argv executed by the native host when the action is invoked.";
      };
    };
  };

  renderAction = action:
    {
      inherit (action) label description input showInPopup command;
    }
    // lib.optionalAttrs (action.contextLabel != null) {
      inherit (action) contextLabel;
    }
    // lib.optionalAttrs (action.contexts != []) {
      inherit (action) contexts;
    }
    // lib.optionalAttrs (action.notifyTag != null) {
      inherit (action) notifyTag;
    };
in {
  options.programs.configured.browser-integration = {
    enable = lib.mkEnableOption "NixOS Integration browser extension (Zen/Firefox, Helium/Chromium) and local Unix socket bridge";

    actions = lib.mkOption {
      type = lib.types.attrsOf actionType;
      default = {};
      description = "Whitelisted local actions exposed in the NixOS Integration browser extension popup and context menus.";
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = [
      ext.browser-ctl
    ];

    xdg.configFile = {
      "nixos-browser-integration/actions.json".text = builtins.toJSON {
        notifyCommand = ["${scripts.nixos-notify}"];
        actions = lib.mapAttrs (_: renderAction) cfg.actions;
      };
      "net.imput.helium/NativeMessagingHosts/dev.niveri.nixos_integration.json" = lib.mkIf hasHelium {
        source = "${ext.native-host}/share/chromium/native-messaging-hosts/dev.niveri.nixos_integration.json";
      };
    };

    programs.helium.flags = lib.mkIf hasHelium (lib.mkAfter [
      "--load-extension=${ext.chromium-unpacked}"
    ]);

    programs.zen-browser = lib.mkIf config.programs.configured.zen.enable {
      nativeMessagingHosts = [ext.native-host];
      policies.ExtensionSettings.${firefoxAddonId} = {
        install_url = "file://${ext.firefox-xpi}/nixos-integration.xpi";
        installation_mode = "force_installed";
      };
      # Zen is compiled with MOZ_REQUIRE_SIGNING = false, but the runtime pref
      # defaults to true; disable it so the Nix-built local .xpi is accepted, and
      # enable experiment_apis for the Firefox-only zenTabs module (gZenWorkspaces /
      # tab.zenStaticLabel) without mutating the signed macOS .app bundle.
      profiles.default.settings = {
        "xpinstall.signatures.required" = false;
        "extensions.experiments.enabled" = true;
      };
    };
  };
}
