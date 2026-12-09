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
    kernelModules = [];
    extraModulePackages = [];
  };

  networking = {
    useDHCP = lib.mkDefault true;
    # GCP default VPC uses a 1460-byte MTU.
    interfaces.ens4.mtu = 1460;
  };

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
}
