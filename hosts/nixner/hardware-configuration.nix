{
  lib,
  modulesPath,
  ...
}: {
  imports = [
    (modulesPath + "/profiles/headless.nix")
    (modulesPath + "/profiles/qemu-guest.nix")
  ];

  boot = {
    growPartition = true;
    kernelParams = [
      "console=tty0"
      "console=ttyS0,115200"
    ];
    initrd.availableKernelModules = ["virtio_scsi" "virtio_pci" "virtio_net"];
    initrd.kernelModules = [];
    # Software watchdog for systemd RuntimeWatchdogSec (GCP e2-medium exposes no hardware WDAT).
    kernelModules = ["softdog"];
    extraModulePackages = [];
  };

  networking = {
    useDHCP = lib.mkDefault true;
    # GCP VPC assigns a dedicated /32 per VM; skip the 6s ARP DAD probe on boot.
    dhcpcd.extraConfig = "noarp";
    # GCP default VPC uses a 1460-byte MTU.
    interfaces.ens4.mtu = 1460;
  };

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
}
