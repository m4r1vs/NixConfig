{
  lib,
  pkgs,
  config,
  systemArgs,
  ...
}:
with lib; let
  cfg = config.configured.limine;
  efiMount = config.boot.loader.efi.efiSysMountPoint;
  efiBootFile = "BOOT${toUpper pkgs.stdenv.hostPlatform.efiArch}.EFI";
in {
  options.configured.limine = {
    enable = mkEnableOption "Enable Limine bootloader.";
    wallpapers = mkOption {
      type = types.listOf types.path;
      default = [../home-manager/wallpaper/Artemis_II_Earthset.jpg];
      description = "List of wallpapers to randomly be chosen from each boot.";
    };
    secureboot = mkOption {
      type = types.bool;
      default = false;
      description = "Enable secureboot using Limine.";
    };
    configLimit = mkOption {
      type = types.int;
      default = 5;
      description = "How many boot entries to show.";
    };
    resolution = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "Resolution to use.";
    };
    windowsPartUUID = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "The PARTUUID of the Windows EFI partition.";
    };
    memtest = mkEnableOption "Enable memtest86+ entry.";
  };

  config = mkIf cfg.enable {
    boot = {
      loader = {
        systemd-boot.enable = mkForce false;
        timeout = 5;
        limine = {
          inherit (cfg) resolution;
          enable = true;
          efiSupport = true;
          secureBoot.enable = cfg.secureboot;
          enrollConfig = cfg.secureboot;
          maxGenerations = cfg.configLimit;
          # Hide Limine's pre-kernel "Loading kernel / Loading module" lines
          # while keeping the boot menu, errors, and panics intact.
          extraConfig = ''
            terse: yes
          '';
          additionalFiles = mkIf cfg.memtest {
            "efi/memtest86/memtest.efi" = "${pkgs.memtest86-efi}/BOOTX64.efi";
          };
          # Mirror the config-enrolled, sbctl-signed Limine image to the UEFI
          # default fallback path so a BIOS update / NVRAM wipe still boots Limine.
          extraInstallCommands = optionalString (!config.boot.loader.limine.efiInstallAsRemovable) ''
            efi=${escapeShellArg efiMount}
            src="$efi/efi/limine/${efiBootFile}"
            dst="$efi/EFI/BOOT/${efiBootFile}"
            ${pkgs.coreutils}/bin/mkdir -p "$efi/EFI/BOOT"
            ${pkgs.coreutils}/bin/cp "$src" "$dst.tmp"
            ${pkgs.coreutils}/bin/mv -f "$dst.tmp" "$dst"
            ${pkgs.coreutils}/bin/sync -f "$efi"
          '';
          extraEntries =
            (optionalString (cfg.windowsPartUUID != null) ''
              /Microslop Windows 11
                  protocol: efi
                  path: guid(${cfg.windowsPartUUID}):/EFI/Microsoft/Boot/bootmgfw.efi
                  comment: League of Legends works there, be warned!
            '')
            + (optionalString cfg.memtest ''
              /Memtest86+
                  protocol: efi
                  path: boot():/EFI/memtest86/memtest.efi
                  comment: Find out if memory is broken (just like mine on April 21st)
            '');
          style = {
            inherit (cfg) wallpapers;
            wallpaperStyle = "stretched";
            interface = {
              branding = "Moin, ${systemArgs.username}@${systemArgs.hostname} :)";
              brandingColor = "#DB8C4B";
              helpHidden = true;
              inherit (cfg) resolution;
            };
            graphicalTerminal = {
              background = "8A15130F";
              foreground = "e6e5df";
              palette = "100f0f;d14d41;879a39;d0a215;4385be;ce5d97;3aa99f;878580";
              brightPalette = "575653;af3029;66800b;ad8301;205ea6;a02f6f;24837b;e6e5df";
              margin = 0;
              font = {
                scale = "2x2";
                spacing = 1;
              };
            };
          };
        };
      };
    };
  };
}
