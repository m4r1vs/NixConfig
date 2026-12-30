{
  systemArgs,
  lib,
  pkgs,
  ...
}: let
  hasGitlabPat = builtins.pathExists ../../secrets/gitlab-pat.age;
in {
  imports = [
    ./disks.nix
    ./hardware-configuration.nix
    ./speaker-eq.nix
  ];

  configured = {
    laptop.enable = true;
    networking.connectivityCheck.enable = true;
    nixCache.enable = true;
    desktop = {
      enable = true;
      windowManagers = {
        hyprland.enable = true;
      };
    };
    limine = {
      memtest = true;
      secureboot = true;
      resolution = "2880x1800";
    };
    # Read with read-tpm-unlock-values.sh on 2026-11-21 (TPM_HARDENINGS.md)
    tpmUnlock = {
      volumeKeyId = "b56faa02df4bf493c765b812cf899c19b28aaab916d89dc9ef03e27abb770712";
      resumeOffset = 533760;
    };
    /*
    Ryzen AI 9 HX 370 NPU. The server runs whisper-large-v3-turbo, which is
    what npu-dictate (SUPER+v, hold to talk) transcribes against.
    */
    npu = {
      enable = true;
      server.enable = true;
    };
    wakewordSecrets.enable = true;
    owly = {
      enable = true;
      settings = {
        allow_untested = true;
        country = "DE";
      };
    };
  };

  /*
  Local CA of the meetovo-backend dev proxy (`dev trust`), so curl and other
  tools trust https://<instance>.localhost. A copy of
  ~/.local/state/meetovo-dev/data/caddy/pki/authorities/local/root.crt; replace
  it when that state directory is recreated (the proxy then makes a new CA).
  */
  security.pki.certificateFiles = [./meetovo-dev-ca.crt];

  hardware = {
    # Uniwill BIOS/EC updates come via the TUXEDO portal, not fwupd/LVFS.
    # Charging profile is set via our uniwill_wmi udev rule below rather than
    # settings.charging-profile (which races ahead of uniwill_wmi init).
    tuxedo-drivers = {
      enable = true;
    };

    /*
    Radeon 890M with ROCm/OpenCL compute. No early KMS: with amdgpu in the
    initrd, the kernel that boots to restore a hibernation image brings the
    GPU up first, and the restored kernel then finds its MES firmware busy
    (gfx_v11_0 resume fails with -110, the screen stays black or garbled)
    */
    amdgpu = {
      initrd.enable = false;
      opencl.enable = true;
    };
  };

  boot = {
    kernelParams = [
      "acpi.ec_no_wakeup=1"
      "amdgpu.gpu_recovery=1"
      /*
      DC_DISABLE_REPLAY: no Panel Replay on the internal panel. After an
      s2idle resume its state changes time out (dmub_replay_enable WARN in
      dmesg), the suspected cause of the panel stuttering until reboot
      */
      "amdgpu.dcdebugmask=0x400"
    ];
  };

  systemd = {
    sleep.settings.Sleep.HibernateMode = "shutdown";

    /*
    polkit runs its PAM helper as a sandboxed unit whose private /dev has
    no camera, so howdy fails and polkit prompts (1Password unlock) fall
    back to the password. Expose the real /dev, allow only the standard
    pseudo devices plus V4L; the rest of upstream's hardening stays.
    */
    services = {
      "polkit-agent-helper@".serviceConfig = {
        PrivateDevices = false;
        DevicePolicy = "closed";
        DeviceAllow = ["char-video4linux rw"];
      };
    };
  };

  services = {
    configured.auto-upgrade = {
      flake = "github:m4r1vs/NixConfig";
      prebuilt = true;
    };

    # NixOS's hardware.tuxedo-drivers.settings.charging-profile writes a udev
    # rule on DRIVER=="tuxedo_keyboard", which fires ~2s before uniwill_wmi
    # initializes and creates charging_profile/charging_profile. Apply the
    # 80% ("stationary") cap once uniwill_wmi actually binds.
    udev.extraRules = ''
      ACTION=="add|bind", SUBSYSTEM=="wmi", DRIVER=="uniwill_wmi", TEST=="/sys/devices/platform/tuxedo_keyboard/charging_profile/charging_profile", RUN+="${pkgs.runtimeShell} -c 'printf stationary > /sys/devices/platform/tuxedo_keyboard/charging_profile/charging_profile'"
    '';

    /*
    Face unlock via the internal IR camera
    */
    howdy = {
      enable = true;
      settings.video.device_path = "/dev/v4l/by-path/pci-0000:65:00.4-usb-0:1:1.2-video-index0";
    };

    /*
    Work VPN for internal services. The daemon starts on boot; log in once
    with `netbird up` (the wrapped CLI already points at our management
    server), the peer config then persists in /var/lib/netbird. Its split DNS
    needs systemd-resolved, which desktop.nix turns on.
    */
    netbird = {
      enable = true;
      ui.enable = false;
      clients.default.environment.NB_MANAGEMENT_URL = "https://netbird.meetovo.dev";
    };

    # Hide the IR camera from browsers/video calls while keeping /dev/video2 usable by Howdy.
    # Match on IR names rather than USB ID 2b7e:c906 (shared with the RGB webcam).
    pipewire.wireplumber.extraConfig."51-disable-ir-camera" = {
      "monitor.v4l2.rules" = [
        {
          matches = [
            {"device.description" = "~.*IR.*";}
            {"device.product.name" = "~.*IR.*";}
            {"api.v4l2.cap.card" = "~.*IR.*";}
          ];
          actions = {
            update-props = {
              "device.disabled" = true;
            };
          };
        }
      ];
    };

    # Friendly names instead of "Ryzen HD Audio Controller Analog Stereo" / "Radeon High Definition
    # Audio Controller Digital Stereo (HDMI 2)". The analog sink serves both speakers and the 3.5mm jack.
    pipewire.wireplumber.extraConfig."51-builtin-audio-names" = {
      "monitor.alsa.rules" = [
        {
          matches = [{"node.name" = "alsa_output.pci-0000_65_00.6.analog-stereo";}];
          actions.update-props = {
            "node.description" = "Built-in Audio";
            "node.nick" = "Built-in Audio";
          };
        }
        {
          # Any profile of the Radeon HDMI/DP audio controller (hdmi-stereo, -extra1, -extra2, surround, ...)
          matches = [{"node.name" = "~alsa_output.pci-0000_65_00.1.*";}];
          actions.update-props = {
            "node.description" = "Display Audio";
            "node.nick" = "Display Audio";
          };
        }
        {
          matches = [{"node.name" = "alsa_input.pci-0000_65_00.6.analog-stereo";}];
          actions.update-props = {
            "node.description" = "Built-in Microphone";
            "node.nick" = "Built-in Microphone";
          };
        }
      ];
    };
  };

  security = {
    /*
    Howdy authenticates sudo and polkit prompts (1Password unlock) on its
    own; every other PAM service keeps password-only auth instead of
    gaining a required second factor.
    */
    pam = {
      howdy.enable = false;
      services = let
        howdy = {
          howdy = {
            enable = true;
            control = "sufficient";
          };
        };
      in {
        sudo = howdy;
        polkit-1 = howdy;
      };
    };
  };

  home-manager.users.${systemArgs.username} = {
    services.configured.rclone-gdrive.enable = true;
    programs.configured = {
      # M3c canary cutover: connect worknix as a thin Host Node to centralized brainix.
      hey-computer.mode = "node";
      npu-dictate.wake = {
        micNode = "alsa_input.pci-0000_65_00.6.analog-stereo";
      };
    };
  };

  age.secrets = let
    userSecret = file: {
      inherit file;
      owner = systemArgs.username;
      group = "users";
      mode = "0400";
    };
  in
    {
      # Server-only hey-computer / messenger bridge secrets are
      # intentionally omitted on worknix in Host Node mode (AC-5); worknix keys
      # stay in secrets/secrets.nix during the 48h soak so generation rollback
      # still decrypts cleanly.
      google-workspace-client-secret = userSecret ../../secrets/google-workspace-client-secret.age; # used locally by rclone-gdrive.service
      slack-mcp-xoxc = userSecret ../../secrets/slack-mcp-xoxc.age;
      slack-mcp-xoxd = userSecret ../../secrets/slack-mcp-xoxd.age;
    }
    // lib.optionalAttrs hasGitlabPat {
      gitlab-pat = userSecret ../../secrets/gitlab-pat.age;
    };

  system = {
    nixos.label = systemArgs.hostname + ".meetovo.de";
  };
}
