{
  config,
  lib,
  pkgs,
  systemArgs,
  ...
}: let
  cominPostDeployHook = pkgs.writeShellScript "comin-post-deploy-hook" ''
    set -euo pipefail
    status="''${COMIN_STATUS:-}"
    if [ "$status" = "done" ]; then
      # Keep at most 2 generations in comin's profile and remove stale pre-comin system
      # generations, then reclaim unreferenced store paths immediately (sites live under
      # /nix/var/nix/profiles/sites/* and keep their own +2 GC roots).
      ${config.nix.package}/bin/nix-env -p /nix/var/nix/profiles/system-profiles/comin --delete-generations +2 || true
      ${config.nix.package}/bin/nix-env -p /nix/var/nix/profiles/system --delete-generations +1 || true
      ${config.nix.package}/bin/nix-collect-garbage
    elif [ -n "$status" ]; then
      details=$(${pkgs.jq}/bin/jq -n \
        --arg status "$status" \
        --arg phase "''${COMIN_PHASE:-deploy}" \
        --arg sha "''${COMIN_GIT_SHA:-unknown}" \
        --arg generation "''${COMIN_GENERATION:-unknown}" \
        --arg error "''${COMIN_ERROR_MSG:-}" \
        '{ status: $status, phase: $phase, commit: $sha, generation: $generation, error: $error }')
      /run/current-system/sw/bin/gcp-log-event ERROR comin_failed \
        "comin ''${COMIN_PHASE:-deploy} failed (status=$status, commit=''${COMIN_GIT_SHA:-unknown})" \
        "$details" || true
    fi
  '';

  autoRebootScript = pkgs.writeShellScript "auto-reboot-if-needed" ''
    set -euo pipefail

    booted_kernel=$(readlink -f /run/booted-system/kernel)
    current_kernel=$(readlink -f /run/current-system/kernel)
    booted_initrd=$(readlink -f /run/booted-system/initrd)
    current_initrd=$(readlink -f /run/current-system/initrd)
    booted_mods=$(readlink -f /run/booted-system/kernel-modules)
    current_mods=$(readlink -f /run/current-system/kernel-modules)

    if [ "$booted_kernel" = "$current_kernel" ] \
      && [ "$booted_initrd" = "$current_initrd" ] \
      && [ "$booted_mods" = "$current_mods" ]; then
      echo "No kernel/initrd/module drift; skipping reboot."
      exit 0
    fi

    if comin_json=$(${config.services.comin.package}/bin/comin status --json 2>/dev/null); then
      busy=$(printf '%s' "$comin_json" | ${pkgs.jq}/bin/jq -r '
        (.builder.is_evaluating // false)
        or (.builder.is_building // false)
        or (.deployer.is_deploying // false)
      ')
      if [ "$busy" = "true" ]; then
        echo "comin is busy evaluating/building/deploying; deferring reboot."
        exit 0
      fi
    fi

    for unit in postgresqlBackup-terratracker.service nix-optimise.service nh-clean.service; do
      if ${pkgs.systemd}/bin/systemctl is-active --quiet "$unit"; then
        echo "$unit is active; deferring reboot."
        exit 0
      fi
    done

    if ${pkgs.systemd}/bin/systemctl list-units --state=activating,active --no-legend 'acme-order-renew-*.service' | grep -q .; then
      echo "An ACME renewal is active; deferring reboot."
      exit 0
    fi

    if ${pkgs.procps}/bin/pgrep -u deploy >/dev/null 2>&1; then
      echo "A CI site deploy is in progress; deferring reboot."
      exit 0
    fi

    echo "Kernel/initrd drift detected and system is idle; initiating scheduled reboot."
    exec ${pkgs.systemd}/bin/systemctl reboot
  '';
in {
  imports = [
    ./alerting.nix
    ./disks.nix
    ./dns.nix
    ./hardware-configuration.nix
    ./postgres.nix
    ./sites.nix
  ];

  services = {
    comin = {
      enable = true;
      debug = true;
      allowForcePushMain = true;
      exporter.listen_address = "127.0.0.1";
      remotes = [
        {
          name = "origin";
          url = "https://github.com/m4r1vs/NixConfig.git";
          branches.main.name = "main";
        }
      ];
      # Retain current + 1 rollback generation so old builds don't fill the 50 GB disk.
      retention = {
        deployment_boot_entry_capacity = 2;
        deployment_successful_capacity = 2;
        deployment_any_capacity = 2;
      };
      postDeploymentCommand = cominPostDeployHook;
    };

    fail2ban.daemonSettings.Definition.loglevel = "DEBUG";
  };

  configured.server = {
    enable = true;
  };

  boot.loader = {
    timeout = 0;
    systemd-boot.bootCounting.enable = true;
  };

  systemd = {
    settings.Manager.RuntimeWatchdogSec = "60s";

    # Gate systemd-bless-boot so boot counting only marks a new kernel/generation
    # as good once networking, SSH, and Nginx are up.
    services.boot-health-check = {
      description = "Verify core server services before blessing boot entry";
      after = ["network-online.target" "sshd.service" "nginx.service"];
      requires = ["network-online.target" "sshd.service" "nginx.service"];
      before = ["boot-complete.target"];
      requiredBy = ["boot-complete.target"];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${pkgs.coreutils}/bin/true";
      };
    };

    services.auto-reboot-if-needed = {
      description = "Reboot into newly deployed kernel/initrd during nightly window if idle";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = autoRebootScript;
      };
    };

    timers.auto-reboot-if-needed = {
      description = "Nightly check for pending kernel/initrd reboot";
      wantedBy = ["timers.target"];
      timerConfig = {
        OnCalendar = "*-*-* 04:30:00";
        Persistent = false;
      };
    };
  };

  # Avoid pinning the ~220 MiB nixpkgs source tree and HTML/info manuals on a small server.
  nixpkgs.flake = {
    setFlakeRegistry = false;
    setNixPath = false;
  };
  documentation = {
    nixos.enable = false;
    doc.enable = false;
    info.enable = false;
  };

  programs.nh.clean.extraArgs = lib.mkForce "--keep 2";

  # SSH is key-only (PasswordAuthentication = false, PermitRootLogin = "no") and
  # mn has no password after nixos-anywhere, so allow wheel passwordless sudo.
  security.sudo.wheelNeedsPassword = false;

  # Compressed in-RAM swap prevents OOM kills during nixos-rebuild/comin on 4 GB RAM.
  zramSwap.enable = true;

  system = {
    nixos.label = systemArgs.hostname + ".niveri.dev";
  };
}
