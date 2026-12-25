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
    nixCache.enable = true;
    nvidia.enable = true;
    razer.enable = true;
    openrgb = {
      enable = true;
      # Gigabyte X570 BIOS reserves the SMBus I/O range (0x0B00-0x0B0F) in ACPI
      # OpRegion \GSA1.SMBI, blocking i2c_piix4 from exposing Corsair RGB RAM.
      allowAcpiResourceConflict = true;
      theme = {
        enable = true;
        dimPercent = 15;
        calibrationFile = ./rgb-calibration.json;
        # Case/board/keyboard get primary; GPU/DRAM/pump get secondary.
        openrgbDevices = [
          {
            id = "ram";
            match = "Corsair Vengeance RGB Pro";
            detector = "Corsair DRAM";
            role = "secondary";
          }
          {
            id = "gpu";
            match = "MSI GeForce RTX 2070 SUPER";
            detector = "MSI GeForce RTX 2070 SUPER Gaming X Trio";
            role = "secondary";
          }
          {
            id = "mobo";
            match = "X570 AORUS ELITE";
            detector = "Gigabyte RGB Fusion 2 USB";
            role = "primary";
          }
        ];
        # Hardware-fixed Corsair USB lighting via liquidctl (no zone-size setup
        # or keepalive daemon needed for Lighting Node Pro).
        liquidctlDevices = [
          {
            id = "fans";
            match = "Lighting Node Pro";
            channel = "sync";
            role = "primary";
            clearFirst = true;
            openrgbSkip = "lighting node pro";
          }
          {
            id = "pump";
            match = "H150i Pro";
            channel = "logo";
            role = "secondary";
            openrgbSkip = "h150i";
          }
        ];
      };
    };
    liquidctl = {
      enable = true;
      devices = [
        {
          match = "Lighting Node Pro";
          initialize = true;
        }
        {
          match = "H150i Pro";
          pumpMode = "balanced";
          # Zero-RPM radiator curve indexed by coolant temperature (°C):
          # fans stay stopped through idle/light desktop use (<= 38 °C), step
          # cleanly to 25% at 39 °C to avoid PWM stall/twitching, then ramp to
          # 100% well below the 60 °C coolant limit.
          # Kept at 6 points because liquidctl 1.16.0's _Base690Lc._prepare_profile
          # checks against asetek._MAX_PROFILE_POINTS (6) instead of max_points (7).
          fanCurves.fan = [
            {
              temp = 20;
              duty = 0;
            }
            {
              temp = 38;
              duty = 0;
            }
            {
              temp = 39;
              duty = 25;
            }
            {
              temp = 43;
              duty = 50;
            }
            {
              temp = 47;
              duty = 75;
            }
            {
              temp = 52;
              duty = 100;
            }
          ];
        }
      ];
    };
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
  services.configured.auto-upgrade = {
    flake = "github:m4r1vs/NixConfig";
    prebuilt = true;
  };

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
      waybar.coolantDevice = "H150i Pro";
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
