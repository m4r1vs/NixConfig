{
  lib,
  config,
  pkgs,
  systemArgs,
  ...
}: let
  cfg = config.configured.openrgb;
  themeCfg = cfg.theme;

  openrgbDeviceType = lib.types.submodule {
    options = {
      id = lib.mkOption {
        type = lib.types.str;
        example = "gpu";
        description = "Short stable device identifier used in calibration JSON and CLI.";
      };
      match = lib.mkOption {
        type = lib.types.str;
        example = "MSI GeForce RTX 2070 SUPER";
        description = "Case-insensitive substring matching the OpenRGB device display name.";
      };
      detector = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "MSI GeForce RTX 2070 SUPER Gaming X Trio";
        description = "OpenRGB detector name (enables single-device fast probing in calibrate commands).";
      };
      role = lib.mkOption {
        type = lib.types.enum ["primary" "secondary"];
        default = "primary";
        description = "Which active theme palette color to apply to this device.";
      };
    };
  };

  liquidctlDeviceType = lib.types.submodule {
    options = {
      id = lib.mkOption {
        type = lib.types.str;
        example = "fans";
        description = "Short stable device identifier used in calibration JSON and CLI.";
      };
      match = lib.mkOption {
        type = lib.types.str;
        example = "Lighting Node Pro";
        description = "Substring passed to `liquidctl --match`.";
      };
      channel = lib.mkOption {
        type = lib.types.str;
        example = "sync";
        description = "liquidctl lighting channel (e.g. `sync`, `logo`, `led1`).";
      };
      role = lib.mkOption {
        type = lib.types.enum ["primary" "secondary"];
        default = "primary";
        description = "Which active theme palette color to apply to this device.";
      };
      clearFirst = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Run `set <channel> color clear` first (required by Corsair Lighting Node Pro so saved_effects do not accumulate).";
      };
      openrgbSkip = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "lighting node pro";
        description = "Case-insensitive substring of the OpenRGB device name to skip so liquidctl owns it.";
      };
    };
  };

  resolvedEnabledDetectors =
    if themeCfg.enabledDetectors != null
    then themeCfg.enabledDetectors
    else let
      fromDevices = lib.filter (x: x != null) (map (d: d.detector) themeCfg.openrgbDevices);
    in
      if fromDevices != []
      then fromDevices
      else null;

  # When enabledDetectors is set, generate an OpenRGB.json at build time that
  # disables all other registered detectors (notably slow I2C DRAM SPD probing
  # and unrelated HID controllers), cutting detection from ~19s to ~1s.
  openrgbConfigFile =
    if resolvedEnabledDetectors == null
    then null
    else
      pkgs.runCommand "openrgb-detectors.json" {
        nativeBuildInputs = [pkgs.python3];
        openrgbSrc = cfg.package.src;
        enabledJson = builtins.toJSON resolvedEnabledDetectors;
      } ''
        python3 - "$openrgbSrc" "$enabledJson" "$out" <<'EOF'
        import json, re, sys
        from pathlib import Path

        src = Path(sys.argv[1]) / "Controllers"
        keep = set(json.loads(sys.argv[2]))
        detectors = {}

        # Extract every literal detector name registered in OpenRGB's source.
        for path in src.rglob("*.cpp"):
            txt = path.read_text(errors="ignore")
            for match in re.finditer(
                r'REGISTER_[A-Z0-9_]*DETECTOR[A-Z0-9_]*\s*\(\s*"([^"]+)"', txt
            ):
                detectors[match.group(1)] = False

        # Also cover macro-defined DRAM/USB detector names that do not use a
        # string literal directly in REGISTER_*DETECTOR.
        for extra in (
            "Patriot Viper",
            "Patriot Viper Steel",
            "Crucial DRAM",
            "ENE DRAM",
            "HyperX DRAM",
            "Corsair Vengeance RGB DRAM",
            "Kingston Fury DDR4 DRAM",
            "Kingston Fury DDR5 DRAM",
            "T-Force Xtreem DDR4 DRAM",
            "Corsair DRAM",
            "Gigabyte RGB Fusion 2 USB",
            "Corsair Lighting Node",
            "Corsair Hydro Series",
            "Corsair Hydro",
            "Keychron",
        ):
            detectors[extra] = False

        for name in keep:
            detectors[name] = True

        Path(sys.argv[3]).write_text(
            json.dumps({"Detectors": {"detectors": detectors}}, sort_keys=True),
            encoding="utf-8",
        )
        EOF
      '';

  themeConfigFile = pkgs.writeText "rgb-theme-config.json" (builtins.toJSON {
    openrgbBin = lib.getExe cfg.package;
    inherit openrgbConfigFile;
    liquidctlBin =
      if config.configured.liquidctl.enable
      then lib.getExe config.configured.liquidctl.package
      else null;
    pgrepBin = "${pkgs.procps}/bin/pgrep";
    calibrationFile =
      if themeCfg.calibrationFile != null
      then "${themeCfg.calibrationFile}"
      else null;
    inherit (themeCfg) paletteFile dimPercent openrgbDevices liquidctlDevices;
    defaultPrimaryHex = systemArgs.theme.primaryColor.hex;
    defaultSecondaryHex = systemArgs.theme.secondaryColor.hex;
  });

  # Lint both Python modules with flake8 and verify unit tests at build time.
  rgbThemeLib =
    pkgs.runCommand "rgb-theme-lib" {
      nativeBuildInputs = [
        pkgs.python3
        pkgs.python3Packages.flake8
      ];
    } ''
      mkdir -p "$out"
      cp ${./color_math.py} "$out/color_math.py"
      cp ${./rgb_theme.py} "$out/rgb_theme.py"
      cp ${./test_rgb_theme.py} "$out/test_rgb_theme.py"
      flake8 --ignore=E203,E501,W503 "$out/color_math.py" "$out/rgb_theme.py" "$out/test_rgb_theme.py"
      python3 -m unittest discover -v -s "$out"
      rm "$out/test_rgb_theme.py"
    '';

  rgbTheme = pkgs.writeShellApplication {
    name = "rgb-theme";
    text = ''
      export PYTHONPATH=${lib.escapeShellArg rgbThemeLib}
      exec ${pkgs.python3}/bin/python3 ${lib.escapeShellArg "${rgbThemeLib}/rgb_theme.py"} \
        --config-json ${lib.escapeShellArg themeConfigFile} "$@"
    '';
  };

  # Legacy/static profile runner (used only when theme.enable = false and profile != null).
  profileApplyScript = pkgs.writeShellApplication {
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
      description = "Directory containing OpenRGB Configuration.json and profiles/ (used when theme.enable = false).";
    };

    profile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        Static OpenRGB profile name to apply on boot and resume when theme.enable = false.
      '';
    };

    theme = {
      enable = lib.mkEnableOption "Sync RGB lighting to ~/.theme/palette.json (and dim on screen lock)";

      paletteFile = lib.mkOption {
        type = lib.types.str;
        default = "/home/${systemArgs.username}/.theme/palette.json";
        defaultText = lib.literalExpression ''"/home/''${systemArgs.username}/.theme/palette.json"'';
        description = "JSON palette file written by custom-wallpaper-theme.";
      };

      calibrationFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = "Path to per-device colorimetric calibration JSON (theme_preprocess + devices.<id>).";
      };

      dimPercent = lib.mkOption {
        type = lib.types.ints.between 0 100;
        default = 15;
        description = "Linear luminance percentage when the screen is locked.";
      };

      enabledDetectors = lib.mkOption {
        type = lib.types.nullOr (lib.types.listOf lib.types.str);
        default = null;
        description = "Optional whitelist of OpenRGB detector names (defaults to detectors declared in openrgbDevices).";
      };

      openrgbDevices = lib.mkOption {
        type = lib.types.listOf openrgbDeviceType;
        default = [];
        description = "OpenRGB-controlled peripherals with stable IDs and theme color roles.";
      };

      liquidctlDevices = lib.mkOption {
        type = lib.types.listOf liquidctlDeviceType;
        default = [];
        description = "Corsair/AIO lighting controllers handled directly via liquidctl hardware-fixed mode.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages =
      [cfg.package]
      ++ lib.optionals themeCfg.enable [rgbTheme];

    services.udev.packages = [cfg.package];

    hardware.i2c.enable = true;

    boot.kernelModules =
      ["i2c-dev"]
      ++ lib.optionals (cfg.motherboard == "amd") ["i2c-piix4"]
      ++ lib.optionals (cfg.motherboard == "intel") ["i2c-i801"];

    boot.kernelParams = lib.optionals cfg.allowAcpiResourceConflict [
      "acpi_enforce_resources=lax"
    ];

    # Non-sticky directory flocked read-only by both root (systemd oneshot) and
    # the desktop user (wallpaper/lockscreen hooks) to serialize RGB updates.
    systemd.tmpfiles.rules = lib.mkIf themeCfg.enable [
      "d /run/rgb-theme 0755 root root -"
    ];

    systemd.services.openrgb-apply = lib.mkIf (themeCfg.enable || cfg.profile != null) {
      description = "Apply OpenRGB hardware lighting (one-shot)";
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
        ExecStart =
          if themeCfg.enable
          then "${lib.getExe rgbTheme} sync"
          else lib.getExe profileApplyScript;
      };
    };
  };
}
