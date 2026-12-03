{
  lib,
  config,
  systemArgs,
  pkgs,
  ...
}:
with lib; let
  cfg = config.services.configured.kmscon;
in {
  options.services.configured.kmscon = {
    enable = mkEnableOption "Enable Kmscon geTTY replacement";
    autologin = mkOption {
      type = types.bool;
      default = false;
      description = "Automatically log in with the default user";
    };
  };
  config = mkIf cfg.enable {
    fonts.packages = [pkgs.nerd-fonts.jetbrains-mono];
    services.getty.autologinUser = mkIf cfg.autologin systemArgs.username;
    services.kmscon = {
      enable = true;
      config = {
        font-name = "JetBrainsMono Nerd Font Mono";
        term = "xterm-256color";
      };
    };
  };
}
