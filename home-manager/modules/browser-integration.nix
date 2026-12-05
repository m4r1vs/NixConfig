{
  config,
  lib,
  pkgs,
  host,
  ...
}: let
  cfg = config.programs.configured.browser-integration;
  ext = pkgs.nixos-browser-extension;
  hostName = "dev.niveri.nixos_integration";
  firefoxAddonId = "nixos-integration@niveri.dev";
  chromiumNativeManifest = "${ext.native-host}/share/chromium/native-messaging-hosts/${hostName}.json";

  actionType = lib.types.submodule {
    options = {
      label = lib.mkOption {
        type = lib.types.str;
        description = "Human-readable action label shown in the extension popup.";
      };
      description = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = "Short helper text displayed beneath the action label.";
      };
      input = lib.mkOption {
        type = lib.types.enum ["none" "active-tab" "extracted-article"];
        default = "none";
        description = "Payload the extension gathers before invoking the action command on stdin.";
      };
      command = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        description = "Command argv executed by the native host when the action is invoked.";
      };
    };
  };
in {
  options.programs.configured.browser-integration = {
    enable = lib.mkEnableOption "NixOS Integration browser extension (Zen/Firefox & Helium/Chromium) and local Unix socket bridge";

    actions = lib.mkOption {
      type = lib.types.attrsOf actionType;
      default = {};
      description = "Whitelisted local actions exposed in the NixOS Integration browser extension popup.";
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = [
      ext.browser-ctl
    ];

    xdg.configFile =
      {
        "nixos-browser-integration/actions.json".text = builtins.toJSON {
          inherit (cfg) actions;
        };
      }
      // lib.optionalAttrs config.programs.configured.helium.enable {
        "net.imput.helium/NativeMessagingHosts/${hostName}.json".source = chromiumNativeManifest;
        "chromium/NativeMessagingHosts/${hostName}.json".source = chromiumNativeManifest;
      };

    xdg.dataFile."nixos-browser-integration/chromium" = lib.mkIf host.isDarwin {
      source = ext.chromium-unpacked;
    };

    home.file."Library/Application Support/net.imput.helium/NativeMessagingHosts/${hostName}.json" = lib.mkIf host.isDarwin {
      source = chromiumNativeManifest;
    };

    programs.zen-browser = lib.mkIf config.programs.configured.zen.enable {
      nativeMessagingHosts = [ext.native-host];
      policies.ExtensionSettings.${firefoxAddonId} = {
        install_url = "file://${ext.firefox-xpi}/nixos-integration.xpi";
        installation_mode = "force_installed";
      };
    };

    programs.helium = lib.mkIf config.programs.configured.helium.enable {
      flags = lib.mkAfter [
        "--load-extension=${ext.chromium-unpacked}"
      ];
    };
  };
}
