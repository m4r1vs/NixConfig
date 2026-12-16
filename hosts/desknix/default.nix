{
  config,
  lib,
  systemArgs,
  ...
}: {
  imports = [
    ./disks.nix
    ./hardware-configuration.nix
  ];

  configured = {
    nvidia.enable = true;
    razer.enable = true;
    # Local Vulkan-accelerated whisper-large-v3-turbo-q5_0 behind an idle-reaping
    # proxy (0 MiB VRAM while idle/gaming), backing npu-dictate & hey-computer.
    whisperStt.enable = true;
    wakewordSecrets.enable = true;
    desktop = {
      enable = true;
      windowManagers = {
        hyprland.enable = true;
      };
    };
    tpmUnlock = {
      volumeKeyId = "b11e3883f3a976b7b791c6685a159e1e615f2b3015f64ce724f46a02358a5180";
      resumeOffset = 533760;
    };
    limine = {
      secureboot = true;
      resolution = "2560x1440";
      memtest = true;
      wallpapers = [
        ../../home-manager/wallpaper/New_York_Garden.jpg
        ../../home-manager/wallpaper/New_York_Subway.jpg
        ../../home-manager/wallpaper/Staten_Island_Ferry.jpg
        ../../home-manager/wallpaper/New_York_Chinatown.jpg
        ../../home-manager/wallpaper/New_York_from_Staten_Island.jpg
      ];
      windowsPartUUID = "bf2df441-4059-45e1-886a-6cf5e8def333";
    };
  };

  hardware.bluetooth.enable = lib.mkForce false;
  services.blueman.enable = lib.mkForce false;
  services.configured.auto-upgrade.flake = "github:m4r1vs/NixConfig";

  /*
  Extra Nvidia Settings
  */
  hardware = {
    nvidia = {
      package = config.boot.kernelPackages.nvidiaPackages.latest;
    };
  };

  home-manager.users.${systemArgs.username} = {
    services.configured.rclone-gdrive.enable = true;
    programs.configured = {
      # Keep hey-computer interactive-only on desknix (no gemini-key-proxy / automation API key).
      hey-computer.proactive.enable = false;
      hyprland.lgUltragear.modes = {
        sdr = "5120x2880@165.06";
        hdr = "5120x2880@165.06";
      };
      # Auna Mic 900 USB (firmware reports "Anua Mic 900")
      npu-dictate.wake.micNode = "alsa_input.usb-Anua_Mic_900_Anua_Mic_900-00.mono-fallback";
    };
  };

  age.secrets.google-workspace-client-secret = {
    file = ../../secrets/google-workspace-client-secret.age;
    owner = systemArgs.username;
    group = "users";
    mode = "0400";
  };

  system = {
    nixos.label = systemArgs.hostname + ".niveri.dev";
  };
}
