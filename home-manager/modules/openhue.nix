{
  lib,
  config,
  pkgs,
  ...
}:
with lib; let
  cfg = config.programs.configured.openhue;
in {
  options.programs.configured.openhue = {
    enable = mkEnableOption "Philips Hue CLI (openhue) and the Manage Lights menu";
  };

  config = mkIf cfg.enable {
    home.packages = [pkgs.openhue-cli];
  };
}
