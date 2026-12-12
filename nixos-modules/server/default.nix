{
  lib,
  config,
  pkgs,
  ...
}:
with lib; let
  cfg = config.configured.server;
in {
  imports = [
    ./services
    ./networking.nix
  ];
  options.configured.server = {
    enable = mkEnableOption "Enable SSH and other stuff that should be available on a remote Server.";
  };

  config = mkIf cfg.enable {
    environment.systemPackages = [pkgs.ghostty.terminfo];
    services = {
      fail2ban.enable = true;
      journald.settings.Journal = {
        MaxRetentionSec = lib.mkDefault "30day";
        MaxFileSec = lib.mkDefault "1day";
        SystemMaxUse = lib.mkDefault "4G";
        SystemKeepFree = lib.mkDefault "5G";
        SystemMaxFileSize = lib.mkDefault "128M";
        Compress = lib.mkDefault "yes";
      };
      openssh = {
        enable = true;
        ports = [22];
        settings = {
          PasswordAuthentication = false;
          KbdInteractiveAuthentication = false;
        };
      };
    };
    networking = {
      firewall = {
        allowedTCPPorts = config.services.openssh.ports;
      };
    };
  };
}
