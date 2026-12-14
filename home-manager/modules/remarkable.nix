{
  config,
  lib,
  pkgs,
  scripts,
  host,
  ...
}: let
  cfg = config.programs.configured.remarkable;
in {
  options.programs.configured.remarkable = {
    enable = lib.mkEnableOption "reMarkable tablet cloud sync (rmapi), Reforma 1969 article-to-PDF CLI, and desktop workflows";

    readingDir = lib.mkOption {
      type = lib.types.str;
      default = "/Reading";
      description = "Default remote folder on reMarkable Cloud for web articles and converted Markdown files.";
    };

    inboxDir = lib.mkOption {
      type = lib.types.str;
      default = "/Inbox";
      description = "Default remote folder on reMarkable Cloud for direct PDF/EPUB uploads.";
    };

    downloadDir = lib.mkOption {
      type = lib.types.str;
      default = "~/Downloads/reMarkable";
      description = "Local directory where documents pulled from reMarkable Cloud are saved.";
    };

    fontFamily = lib.mkOption {
      type = lib.types.str;
      default = "Reforma 1969";
      description = "Primary serif body font family used when rendering articles and Markdown to PDF.";
    };

    sansFontFamily = lib.mkOption {
      type = lib.types.str;
      default = "Reforma 2018";
      description = "Secondary sans-serif font family used for metadata, running headers, and page numbers.";
    };

    sshUsbHost = lib.mkOption {
      type = lib.types.str;
      default = "10.11.99.1";
      description = "IP address or hostname for the reMarkable USB-C interface (`Host remarkable-usb`).";
    };

    sshWifiHost = lib.mkOption {
      type = lib.types.str;
      default =
        if host.isDev
        then "192.168.0.212"
        else "";
      description = "IP address or hostname for the reMarkable Wi-Fi interface (`Host remarkable remarkable-wifi`). Leave empty to disable the Wi-Fi alias.";
    };
  };

  config = lib.mkIf cfg.enable {
    xdg.configFile."remarkable/config.json".text = builtins.toJSON {
      inherit (cfg) readingDir inboxDir downloadDir fontFamily sansFontFamily sshUsbHost sshWifiHost;
      sshUsbAlias =
        if cfg.sshUsbHost != ""
        then "remarkable-usb"
        else "";
      sshWifiAlias =
        if cfg.sshWifiHost != ""
        then "remarkable"
        else "";
    };

    programs.configured.browser-integration.actions."remarkable.send-article" = lib.mkIf config.programs.configured.browser-integration.enable {
      label = "Send Page to reMarkable";
      contextLabel = "Send to reMarkable";
      description = "Typeset article in ${cfg.fontFamily} and upload to ${cfg.readingDir}";
      input = "extracted-article";
      contexts = ["link"];
      notifyTag = "remarkable-send";
      command = [
        "${scripts.remarkable-ctl}"
        "send-article"
        "--stdin"
        "--force"
        "--notify"
        "--json"
      ];
    };

    home.packages =
      [
        pkgs.rmapi
        (pkgs.writeShellScriptBin "remarkable-ctl" ''exec ${scripts.remarkable-ctl} "$@"'')
      ]
      ++ lib.optionals host.isGraphical [
        (pkgs.writeShellScriptBin "rofi-remarkable" ''exec ${scripts.rofi-remarkable} "$@"'')
        (pkgs.writeShellScriptBin "send-to-remarkable" ''exec ${scripts.send-to-remarkable} "$@"'')
      ];
  };
}
