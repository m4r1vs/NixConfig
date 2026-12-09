{systemArgs, ...}: {
  imports = [
    ./disks.nix
    ./hardware-configuration.nix
  ];

  services = {
    comin = {
      enable = true;
      debug = true;
      allowForcePushMain = true;
      remotes = [
        {
          name = "origin";
          url = "https://github.com/m4r1vs/NixConfig.git";
          branches.main.name = "main";
        }
      ];
    };
  };

  configured.server = {
    enable = true;
  };

  # SSH is key-only (PasswordAuthentication = false, PermitRootLogin = "no") and
  # mn has no password after nixos-anywhere, so allow wheel passwordless sudo.
  security.sudo.wheelNeedsPassword = false;

  # Compressed in-RAM swap prevents OOM kills during nixos-rebuild/comin on 4 GB RAM.
  zramSwap.enable = true;

  system = {
    nixos.label = systemArgs.hostname + ".niveri.dev";
  };
}
