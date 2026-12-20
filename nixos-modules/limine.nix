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
  hasWindows = cfg.enable && cfg.windowsPartUUID != null;

  windowsBootNextHelper = pkgs.writeShellApplication {
    name = "set-windows-bootnext";
    runtimeInputs = [
      pkgs.efibootmgr
      pkgs.gawk
    ];
    text = ''
      if [ "$#" -ne 0 ]; then
        echo "Usage: set-windows-bootnext (takes no arguments)" >&2
        exit 1
      fi

      partuuid=${escapeShellArg (toLower cfg.windowsPartUUID)}
      label=${escapeShellArg cfg.windowsBootEntry}

      entries=$(efibootmgr -v)

      # Prefer matching by the configured Windows ESP PARTUUID + bootmgfw.efi,
      # falling back to an exact match on the UEFI boot entry label.
      bootnum=$(
        printf '%s\n' "$entries" | awk -v partuuid="$partuuid" -v label="$label" '
          /^Boot[0-9A-Fa-f]{4}[* ] / {
            num = substr($1, 5, 4)
            line = $0
            sub(/^Boot[0-9A-Fa-f]{4}[* ] /, "", line)
            tab = index(line, "\t")
            entry_label = tab > 0 ? substr(line, 1, tab - 1) : line
            lower_rest = tab > 0 ? tolower(substr(line, tab + 1)) : ""

            if (by_uuid == "" && index(lower_rest, partuuid) > 0 && index(lower_rest, "bootmgfw.efi") > 0) {
              by_uuid = num
            }
            if (by_label == "" && tolower(entry_label) == tolower(label)) {
              by_label = num
            }
          }
          END {
            if (by_uuid != "") print by_uuid
            else if (by_label != "") print by_label
          }
        '
      )

      if [ -z "$bootnum" ]; then
        echo "Could not find UEFI boot entry for Windows (PARTUUID=$partuuid, label='$label')." >&2
        exit 1
      fi

      exec efibootmgr --quiet --bootnext "$bootnum"
    '';
  };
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
    windowsBootEntry = mkOption {
      type = types.str;
      default = "Windows Boot Manager";
      description = "UEFI boot entry label for Windows, used by Limine efi_boot_entry and the BootNext reboot helper.";
    };
    windowsRebootHelper = mkOption {
      type = types.nullOr types.package;
      readOnly = true;
      default =
        if hasWindows
        then windowsBootNextHelper
        else null;
      description = "Locked-down root helper that sets UEFI BootNext to the Windows Boot Manager entry.";
    };
    memtest = mkEnableOption "Enable memtest86+ entry.";
  };

  config = mkIf cfg.enable {
    security.sudo.extraRules = mkIf hasWindows [
      {
        users = [systemArgs.username];
        commands = [
          {
            command = "${cfg.windowsRebootHelper}/bin/set-windows-bootnext";
            options = ["NOPASSWD"];
          }
        ];
      }
    ];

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
            # Use efi_boot_entry (BootNext + warm reboot) instead of EFI chainloading
            # so UEFI boots bootmgfw.efi directly without Limine/sbctl in PCR 4/7,
            # keeping BitLocker auto-unlock consistent with direct UEFI BootNext reboots.
            (optionalString (cfg.windowsPartUUID != null) ''
              /Microslop Windows 11
                  protocol: efi_boot_entry
                  entry: ${cfg.windowsBootEntry}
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
