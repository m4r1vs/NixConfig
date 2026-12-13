{
  lib,
  config,
  ...
}:
with lib; let
  inherit (config.configured.host) isDesktop;
  cfg = config.configured.nvidia;
in {
  options.configured.nvidia = {
    enable = mkEnableOption "Enable NVidia Driver";
  };
  config = mkIf cfg.enable {
    # NixOS's nvidia module only puts nvidia/nvidia_modeset/nvidia_drm into
    # boot.kernelModules when services.xserver.enable is true. Pure Wayland
    # desktop hosts still need nvidia_drm loaded in stage 2 for Plymouth and
    # the compositor.
    boot.kernelModules = mkIf isDesktop [
      "nvidia"
      "nvidia_modeset"
      "nvidia_drm"
    ];
    services = mkIf isDesktop {
      xserver.videoDrivers = ["nvidia"];
    };
    hardware = {
      nvidia-container-toolkit.enable = true;
      graphics = {
        enable = true;
      };
      nvidia = {
        # Required choice for drivers >= 560; open modules need Turing or newer
        open = mkDefault true;
        modesetting.enable = true;
        powerManagement.enable = true;
        powerManagement.finegrained = false;
        nvidiaSettings = isDesktop;
      };
    };
  };
}
