{
  lib,
  config,
  pkgs,
  systemArgs,
  ...
}: let
  cfg = config.configured.openrgb;

  # Copy the profile and supporting config into an ephemeral writable directory
  # before invoking OpenRGB as root so we never leave root-owned logs or state
  # files inside the user's ~/.config/OpenRGB (and read-only Nix store paths
  # work out of the box too).
  applyScript = pkgs.writeShellApplication {
    name = "openrgb-apply";
    runtimeInputs = [
      cfg.package
      pkgs.coreutils
    ];
    text = ''
      config_dir=${lib.escapeShellArg cfg.configDir}
      raw_profile=${lib.escapeShellArg cfg.profile}
      profile_name="''${raw_profile%.json}"
      profile_name="''${profile_name%.orp}"

      json_profile="$config_dir/profiles/$profile_name.json"
      legacy_profile="$config_dir/$profile_name.orp"

      if [ ! -f "$json_profile" ] && [ ! -f "$legacy_profile" ]; then
        echo "openrgb-apply: profile '$profile_name' not found in '$config_dir' (expected $json_profile or $legacy_profile); skipping."
        exit 0
      fi

      workdir="$(mktemp -d /run/openrgb-apply.XXXXXX)"
      trap 'rm -rf "$workdir"' EXIT

      mkdir -p "$workdir/profiles"
      for f in Configuration.json OpenRGB.json sizes.ors; do
        if [ -f "$config_dir/$f" ]; then
          cp --no-preserve=mode,ownership "$config_dir/$f" "$workdir/$f"
        fi
      done

      if [ -f "$json_profile" ]; then
        cp --no-preserve=mode,ownership "$json_profile" "$workdir/profiles/$profile_name.json"
      else
        cp --no-preserve=mode,ownership "$legacy_profile" "$workdir/$profile_name.orp"
      fi

      openrgb --config "$workdir" --noautoconnect --profile "$profile_name"
    '';
  };
in {
  options.configured.openrgb = {
    enable = lib.mkEnableOption "Daemonless one-shot OpenRGB hardware lighting control";

    package = lib.mkPackageOption pkgs "openrgb" {};

    motherboard = lib.mkOption {
      type = lib.types.nullOr (lib.types.enum ["amd" "intel"]);
      default =
        if config.hardware.cpu.intel.updateMicrocode
        then "intel"
        else if config.hardware.cpu.amd.updateMicrocode
        then "amd"
        else null;
      defaultText = lib.literalExpression ''
        if config.hardware.cpu.intel.updateMicrocode then "intel"
        else if config.hardware.cpu.amd.updateMicrocode then "amd"
        else null
      '';
      description = "CPU/chipset family for loading the motherboard SMBus driver (i2c-piix4 or i2c-i801).";
    };

    allowAcpiResourceConflict = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Add acpi_enforce_resources=lax to boot.kernelParams so the SMBus driver
        can bind when the motherboard BIOS reserves the SMBus I/O range in an
        ACPI OpRegion (required on boards like Gigabyte X570 to detect RGB RAM).
      '';
    };

    configDir = lib.mkOption {
      type = lib.types.str;
      default = "/home/${systemArgs.username}/.config/OpenRGB";
      defaultText = lib.literalExpression ''"/home/''${systemArgs.username}/.config/OpenRGB"'';
      description = "Directory containing OpenRGB Configuration.json and profiles/.";
    };

    profile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "default";
      description = ''
        Profile name to apply on boot and resume (without .json/.orp extension).
        Set to null to install OpenRGB and udev rules without a startup oneshot.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [cfg.package];
    services.udev.packages = [cfg.package];

    hardware.i2c.enable = true;

    boot.kernelModules =
      ["i2c-dev"]
      ++ lib.optionals (cfg.motherboard == "amd") ["i2c-piix4"]
      ++ lib.optionals (cfg.motherboard == "intel") ["i2c-i801"];

    boot.kernelParams = lib.optionals cfg.allowAcpiResourceConflict [
      "acpi_enforce_resources=lax"
    ];

    systemd.services.openrgb-apply = lib.mkIf (cfg.profile != null) {
      description = "Apply OpenRGB hardware lighting profile (one-shot)";
      wantedBy = [
        "multi-user.target"
        "suspend.target"
        "hibernate.target"
        "hybrid-sleep.target"
        "suspend-then-hibernate.target"
      ];
      after = [
        "local-fs.target"
        "systemd-modules-load.service"
        "liquidctl-apply.service"
        "suspend.target"
        "hibernate.target"
        "hybrid-sleep.target"
        "suspend-then-hibernate.target"
      ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe applyScript;
      };
    };
  };
}
