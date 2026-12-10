{
  config,
  lib,
  pkgs,
  systemArgs,
  ...
}: let
  cominPostDeployGc = pkgs.writeShellScript "comin-post-deploy-gc" ''
    set -euo pipefail
    if [ "''${COMIN_STATUS:-}" = "done" ]; then
      # Keep at most 2 generations in comin's profile and remove stale pre-comin system
      # generations, then reclaim unreferenced store paths immediately (sites live under
      # /nix/var/nix/profiles/sites/* and keep their own +2 GC roots).
      ${config.nix.package}/bin/nix-env -p /nix/var/nix/profiles/system-profiles/comin --delete-generations +2 || true
      ${config.nix.package}/bin/nix-env -p /nix/var/nix/profiles/system --delete-generations +1 || true
      ${config.nix.package}/bin/nix-collect-garbage
    fi
  '';
in {
  imports = [
    ./disks.nix
    ./dns.nix
    ./hardware-configuration.nix
    ./postgres.nix
    ./sites.nix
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
      # Retain current + 1 rollback generation so old builds don't fill the 50 GB disk.
      retention = {
        deployment_boot_entry_capacity = 2;
        deployment_successful_capacity = 2;
        deployment_any_capacity = 2;
      };
      postDeploymentCommand = cominPostDeployGc;
    };
  };

  configured.server = {
    enable = true;
  };

  # Avoid pinning the ~220 MiB nixpkgs source tree and HTML/info manuals on a small server.
  nixpkgs.flake = {
    setFlakeRegistry = false;
    setNixPath = false;
  };
  documentation = {
    nixos.enable = false;
    doc.enable = false;
    info.enable = false;
  };

  programs.nh.clean.extraArgs = lib.mkForce "--keep 2";

  # SSH is key-only (PasswordAuthentication = false, PermitRootLogin = "no") and
  # mn has no password after nixos-anywhere, so allow wheel passwordless sudo.
  security.sudo.wheelNeedsPassword = false;

  # Compressed in-RAM swap prevents OOM kills during nixos-rebuild/comin on 4 GB RAM.
  zramSwap.enable = true;

  system = {
    nixos.label = systemArgs.hostname + ".niveri.dev";
  };
}
