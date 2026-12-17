{
  lib,
  config,
  pkgs,
  ...
}:
with lib; let
  cfg = config.programs.configured.docker-darwin;
in {
  options.programs.configured.docker-darwin = {
    enable = mkEnableOption "Enable Docker on Darwin";
  };
  config = mkIf cfg.enable {
    home.packages = with pkgs; [
      docker
      docker-credential-helpers
      docker-compose
      colima
    ];

    # VM sizing only: colima is still started by hand (no launchd service) and
    # docker keeps its current context. Settings merge into the existing
    # colima.yaml, so colima's own keys stay.
    services.colima = {
      enable = true;
      colimaHomeDir = ".colima";
      profiles.default = {
        isActive = false;
        isService = false;
        setDockerHost = false;
        mutableSettings = true;
        settings = {
          cpu = 6;
          memory = 18;
          disk = 100;
          arch = "aarch64";
          runtime = "docker";
          vmType = "vz";
          mountType = "virtiofs";
        };
      };
    };
  };
}
