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

  networking.useDHCP = lib.mkDefault true;

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
}
