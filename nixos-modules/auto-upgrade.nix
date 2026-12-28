{
  lib,
  config,
  pkgs,
  systemArgs,
  ...
}: let
  cfg = config.services.configured.auto-upgrade;
  hostRegex = "^/nix/store/[a-z0-9]{32}-nixos-system-${lib.escapeRegex systemArgs.hostname}-[^/]+$";

  # "github:owner/repo" builds nixosConfigurations.<hostname>, "…#name" picks
  # another attribute, as with nixos-rebuild --flake
  flakeParts = lib.splitString "#" cfg.flake;
  flakeUri = lib.head flakeParts;
  flakeAttr =
    if lib.length flakeParts > 1
    then lib.elemAt flakeParts 1
    else systemArgs.hostname;
  installable = "${flakeUri}#nixosConfigurations.${flakeAttr}.config.system.build.toplevel";

  # What git fetches for `prebuilt`
  gitUrl =
    if lib.hasPrefix "github:" flakeUri
    then "https://github.com/${lib.removePrefix "github:" flakeUri}"
    else lib.removePrefix "git+" flakeUri;

  # CI adds the file .comin/<hostname> to deploy-<hostname>, on top of the commit
  # of main it was built from, see ci/advance-deploy-branch.sh
  downloadSystem = ''
    set -o nounset -o pipefail

    TMP_DIR="$(mktemp -d)"
    trap 'rm -rf -- "$TMP_DIR"' EXIT

    git init --quiet --bare "$TMP_DIR/repo"
    cd "$TMP_DIR/repo"
    git remote add origin ${lib.escapeShellArg gitUrl}
    git fetch --quiet --depth=2 --filter=blob:none origin main ${lib.escapeShellArg "deploy-${systemArgs.hostname}"}

    if [ "$(git rev-parse ${lib.escapeShellArg "origin/deploy-${systemArgs.hostname}^1"})" != "$(git rev-parse origin/main)" ]; then
      echo "CI has not built the newest commit yet, nothing to install"
      exit 0
    fi

    SYSTEM_PATH="$(git show ${lib.escapeShellArg "origin/deploy-${systemArgs.hostname}:.comin/${systemArgs.hostname}"})"
    HOST_RE='${hostRegex}'

    if [[ ! "$SYSTEM_PATH" =~ $HOST_RE ]]; then
      echo "Refusing a system that is not for ${systemArgs.hostname}: $SYSTEM_PATH" >&2
      exit 1
    fi

    # Only downloads: given a finished path, Nix cannot build. It checks the
    # signature. The link keeps the garbage collector away until it is installed.
    nix-store --realise "$SYSTEM_PATH" --add-root "$TMP_DIR/system"

    ${config.system.build.nixos-rebuild}/bin/nixos-rebuild boot --no-reexec --store-path "$SYSTEM_PATH"
  '';

  bootHelper = pkgs.writeShellApplication {
    name = "auto-upgrade-boot";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.systemd
      config.nix.package
      config.system.build.nixos-rebuild
    ];
    text = ''
      if [ "$#" -ne 1 ]; then
        echo "Usage: auto-upgrade-boot <system-store-path>" >&2
        exit 1
      fi

      SYSTEM_PATH="$(readlink -f -- "$1")"
      HOST_RE='${hostRegex}'

      if [[ ! "$SYSTEM_PATH" =~ $HOST_RE ]]; then
        echo "Refusing invalid system store path: $SYSTEM_PATH" >&2
        exit 1
      fi

      if ! nix-store --check-validity "$SYSTEM_PATH" >/dev/null 2>&1; then
        echo "Refusing unregistered store path: $SYSTEM_PATH" >&2
        exit 1
      fi

      if [ ! -f "$SYSTEM_PATH/nixos-version" ] || [ ! -x "$SYSTEM_PATH/bin/switch-to-configuration" ]; then
        echo "Path is not a valid NixOS system closure: $SYSTEM_PATH" >&2
        exit 1
      fi

      exec nixos-rebuild boot --no-reexec --store-path "$SYSTEM_PATH"
    '';
  };

  switchHelper = pkgs.writeShellApplication {
    name = "auto-upgrade-switch";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.systemd
      config.nix.package
      config.system.build.nixos-rebuild
    ];
    text = ''
      if [ "$#" -ne 0 ]; then
        echo "Usage: auto-upgrade-switch (takes no arguments)" >&2
        exit 1
      fi

      SYSTEM_PATH="$(readlink -f -- /nix/var/nix/profiles/system)"
      HOST_RE='${hostRegex}'

      if [[ ! "$SYSTEM_PATH" =~ $HOST_RE ]]; then
        echo "Refusing invalid system profile path: $SYSTEM_PATH" >&2
        exit 1
      fi

      if [ ! -f "$SYSTEM_PATH/nixos-version" ] || [ ! -x "$SYSTEM_PATH/bin/switch-to-configuration" ]; then
        echo "Profile is not a valid NixOS system closure: $SYSTEM_PATH" >&2
        exit 1
      fi

      # boot already updated /nix/var/nix/profiles/system and the bootloader;
      # test activates the exact same generation live without creating a
      # duplicate generation or re-running bootloader installation.
      exec nixos-rebuild test --no-reexec --store-path "$SYSTEM_PATH"
    '';
  };
in {
  options.services.configured.auto-upgrade = {
    enable = lib.mkEnableOption "Privileged boot and switch helpers for automated NixOS upgrades";
    flake = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "github:owner/nixos-config";
      description = ''
        Flake this host is built from. When set, the auto-upgrade user service
        pushes its flake.lock update and then starts auto-upgrade-boot.service,
        which builds this flake's head as root and installs it for the next
        boot. Root fetches it without credentials, so it must be public (or
        otherwise readable by root). Without a fragment it builds
        nixosConfigurations.<hostname>; "#name" picks another attribute.

        When null, the user service builds the system itself and installs it
        through a passwordless sudo helper, which lets any program running as
        the user become root.
      '';
    };
    prebuilt = lib.mkEnableOption ''
      downloading the finished system instead of updating flake.lock and
      building here. CI has to update the inputs of `flake`, build this host,
      upload it to a cache this host trusts and name the result in the branch
      deploy-<hostname> (.github/workflows/workstations.yml). Root fetches a private `flake`
      of the form git+ssh:// with whatever SSH key it has for that host. A manual rebuild
      does not depend on any of it'';
    bootHelper = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      default = bootHelper;
      description = "Locked-down root helper that installs a pre-built NixOS system closure for the next boot. Only granted while `flake` is null.";
    };
    switchHelper = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      default = switchHelper;
      description = "Locked-down root helper that activates /nix/var/nix/profiles/system live.";
    };
  };

  config = lib.mkIf cfg.enable (lib.mkMerge [
    {
      assertions = [
        {
          assertion = cfg.flake == null || lib.length flakeParts <= 2;
          message = "services.configured.auto-upgrade.flake may contain at most one '#'.";
        }
        {
          assertion = cfg.prebuilt -> cfg.flake != null && builtins.match "github:[^/#]+/[^/#]+|git\\+(ssh|https)://[^?#]+" cfg.flake != null && config.configured.nixCache.enable;
          message = "services.configured.auto-upgrade.prebuilt needs a flake of the form github:owner/repo or git+ssh://host/path and configured.nixCache.enable.";
        }
      ];

      # Only ever activates /nix/var/nix/profiles/system, which only root can
      # change, so it cannot be pointed at a system the user built
      security.sudo.extraRules = [
        {
          users = [systemArgs.username];
          commands = [
            {
              command = "${cfg.switchHelper}/bin/auto-upgrade-switch";
              options = ["NOPASSWD"];
            }
          ];
        }
      ];
    }

    (lib.mkIf (cfg.flake == null) {
      warnings = [
        (lib.concatStringsSep " " [
          "services.configured.auto-upgrade.flake is not set, so auto-upgrade installs"
          "a system built by ${systemArgs.username} through a passwordless sudo helper,"
          "which lets any program running as ${systemArgs.username} become root."
          "Set it to the flake this host is built from (for example"
          "\"github:owner/nixos-config\"); the system is then built as root from"
          "that remote instead."
        ])
      ];

      security.sudo.extraRules = [
        {
          users = [systemArgs.username];
          commands = [
            {
              command = "${cfg.bootHelper}/bin/auto-upgrade-boot";
              options = ["NOPASSWD"];
            }
          ];
        }
      ];
    })

    (lib.mkIf (cfg.flake != null) {
      /*
      Installs whatever the remote's head is, built here or by CI. It takes no input
      from the user who starts it, so starting it cannot install anything
      that has not been pushed to the flake.
      */
      systemd.services.auto-upgrade-boot = {
        description =
          if cfg.prebuilt
          then "Download the newest NixOS system and install it for the next boot"
          else "Build the pushed NixOS configuration and install it for the next boot";
        restartIfChanged = false;
        unitConfig.X-StopOnRemoval = false;
        serviceConfig.Type = "oneshot";
        environment =
          config.nix.envVars
          // {HOME = "/root";}
          // config.networking.proxy.envVars;
        path = [
          pkgs.coreutils
          pkgs.gitMinimal
          pkgs.gnutar
          pkgs.gzip
          pkgs.xz.bin
          config.nix.package.out
          config.programs.ssh.package
        ];
        script =
          if cfg.prebuilt
          then downloadSystem
          else ''
            set -o nounset -o pipefail

            # --refresh: resolve the head that was pushed moments ago, not a cached one
            SYSTEM_PATH="$(nix build --refresh --no-link --print-out-paths ${lib.escapeShellArg installable})"
            HOST_RE='${hostRegex}'

            if [[ ! "$SYSTEM_PATH" =~ $HOST_RE ]]; then
              echo "Refusing a system that is not for ${systemArgs.hostname}: $SYSTEM_PATH" >&2
              exit 1
            fi

            exec ${config.system.build.nixos-rebuild}/bin/nixos-rebuild boot --no-reexec --store-path "$SYSTEM_PATH"
          '';
      };

      # The auto-upgrade user service may start that one unit and nothing else
      security.polkit = {
        enable = true;
        extraConfig = ''
          polkit.addRule(function (action, subject) {
            if (action.id == "org.freedesktop.systemd1.manage-units" &&
                action.lookup("unit") == "auto-upgrade-boot.service" &&
                action.lookup("verb") == "start" &&
                subject.user == ${builtins.toJSON systemArgs.username}) {
              return polkit.Result.YES;
            }
          });
        '';
      };
    })
  ]);
}
