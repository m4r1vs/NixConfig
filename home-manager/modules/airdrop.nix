{
  config,
  lib,
  pkgs,
  scripts,
  systemArgs,
  ...
}: let
  cfg = config.programs.configured.airdrop;
in {
  options.programs.configured.airdrop = {
    enable = lib.mkEnableOption "Owly AirDrop Rofi menu, SwayNC notifications, and Yazi file picker";

    downloadDir = lib.mkOption {
      type = lib.types.str;
      default = "~/Downloads/AirDrop";
      description = "Directory where incoming AirDrop files are saved.";
    };

    autoAcceptFrom = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "Marius' NixBook"
        "nixbook"
      ];
      description = "Sender computer names to auto-accept when auto-accept is toggled on (case-insensitive, straight/curly apostrophe normalized).";
    };

    deviceName = lib.mkOption {
      type = lib.types.str;
      default = systemArgs.hostname;
      description = "Device name announced to nearby Apple devices.";
    };
  };

  config = lib.mkIf cfg.enable {
    xdg.configFile."rofi-airdrop/config.json".text = builtins.toJSON {
      inherit (cfg) downloadDir autoAcceptFrom deviceName;
    };

    home.packages = [
      (pkgs.writeShellScriptBin "rofi-airdrop" ''exec ${scripts.rofi-airdrop} "$@"'')
    ];
  };
}
