{systemArgs, ...}: {
  imports = [
    ./disks.nix
    ./hardware-configuration.nix
  ];

  configured = {
    laptop.enable = true;
    networking.connectivityCheck.enable = true;
    desktop = {
      enable = true;
      windowManagers = {
        hyprland.enable = true;
      };
    };
    limine = {
      memtest = true;
      secureboot = true;
      resolution = "1920x1080";
    };
  };

  services = {
    configured.auto-upgrade.flake = "github:m4r1vs/NixConfig";

    /*
    Blinking ThinkPad LED
    */
    thinkmorse = {
      message = "Hallo Welt";
      enable = true;
    };

    # TODO: Add fingerpint support either by installing a different sensor or packaging https://aur.archlinux.org/cgit/aur.git/tree/PKGBUILD?h=libfprint-goodixtls-55x4
  };

  system = {
    nixos.label = systemArgs.hostname + ".niveri.dev";
  };
}
