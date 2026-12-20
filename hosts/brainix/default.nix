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
      ${config.nix.package}/bin/nix-env -p /nix/var/nix/profiles/system-profiles/comin --delete-generations +2 || true
      ${config.nix.package}/bin/nix-env -p /nix/var/nix/profiles/system --delete-generations +1 || true
      ${config.nix.package}/bin/nix-collect-garbage
    fi
    # Deploy/eval/build/fetch failure and recovery alerting is handled solely by
    # brainix-health-check.service (alerting.nix) to avoid duplicate alerts.
  '';

  bootHealthCheckScript = pkgs.writeShellScript "boot-health-check" ''
    set -euo pipefail
    for unit in network-online.target sshd.service nginx.service; do
      if ! ${pkgs.systemd}/bin/systemctl is-active --quiet "$unit"; then
        echo "Required boot unit $unit is not active" >&2
        exit 1
      fi
    done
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

    for unit in nix-optimise.service nh-clean.service; do
      if ${pkgs.systemd}/bin/systemctl is-active --quiet "$unit"; then
        echo "$unit is active; deferring reboot."
        exit 0
      fi
    done

    if ${pkgs.systemd}/bin/systemctl list-units --state=activating,active --no-legend 'acme-order-renew-*.service' | grep -q .; then
      echo "An ACME renewal is active; deferring reboot."
      exit 0
    fi

    # M1/M3 hook: defer reboot whenever hey-computer reports active threads or coding sessions.
    if [ -e /run/hey-computer/active-work.lock ]; then
      echo "hey-computer reports active work; deferring reboot."
      exit 0
    fi

    echo "Kernel/initrd drift detected and system is idle; initiating scheduled reboot."
    exec ${pkgs.systemd}/bin/systemctl reboot
  '';
in {
  imports = [
    ./alerting.nix
    ./disks.nix
    ./hardware-configuration.nix
  ];

  services = {
    comin = {
      enable = true;
      allowForcePushMain = true;
      exporter.listen_address = "127.0.0.1";
      remotes = [
        {
          name = "origin";
          url = "https://github.com/m4r1vs/NixConfig.git";
          branches.main.name = "main";
        }
      ];
      retention = {
        deployment_boot_entry_capacity = 2;
        deployment_successful_capacity = 2;
        deployment_any_capacity = 2;
      };
      postDeploymentCommand = cominPostDeployHook;
    };

    dbus.enable = true;

    # Edge Nginx base configuration. ACME vhosts for hc.niveri.dev and
    # api.hc.niveri.dev are added once DNS records are pushed & live on nixner.
    nginx = {
      enable = true;
      enableReload = true;
      logError = "stderr info";
      recommendedOptimisation = true;
      recommendedProxySettings = true;
      recommendedTlsSettings = true;
      recommendedGzipSettings = true;
      virtualHosts."_" = {
        default = true;
        rejectSSL = true;
        locations."/".return = "444";
      };
    };

    logrotate.settings.nginx = {
      frequency = "daily";
      rotate = 30;
      maxsize = "100M";
    };
  };

  configured.server = {
    enable = true;
    services.netbird-gitlab.enable = true;
  };

  networking.firewall.allowedTCPPorts = [80 443];

  security = {
    acme = {
      acceptTerms = true;
      defaults.email = "marius.niveri@gmail.com";
    };
    # SSH is IAP-only and key-only (PasswordAuthentication = false, PermitRootLogin = "no").
    sudo.wheelNeedsPassword = false;
  };

  boot.loader = {
    timeout = 0;
    systemd-boot.bootCounting.enable = true;
  };

  # Dedicated OS users for centralized hey-computer and isolated coding sandboxes.
  # hey-computer is a normal user with linger so systemd --user + D-Bus Secret
  # Service (/run/user/<uid>/bus) stay available for headless agy OAuth.
  users = {
    groups = {
      hey-computer = {};
      hc-sandbox = {};
    };
    users = {
      hey-computer = {
        isNormalUser = true;
        group = "hey-computer";
        home = "/var/lib/hey-computer";
        createHome = true;
        linger = true;
        shell = pkgs.bash;
      };
      hc-sandbox = {
        isSystemUser = true;
        group = "hc-sandbox";
        home = "/var/lib/hc-sandboxes";
        createHome = true;
        shell = pkgs.bash;
      };
    };
  };

  systemd = {
    settings.Manager.RuntimeWatchdogSec = "60s";

    tmpfiles.rules = [
      "d /var/lib/hey-computer 0700 hey-computer hey-computer -"
      "d /var/lib/hey-computer/vault 0700 hey-computer hey-computer -"
      "d /var/lib/hc-sandboxes 0750 hc-sandbox hc-sandbox -"
    ];

    slices."hc-sandbox".sliceConfig = {
      MemoryHigh = "3G";
      MemoryMax = "4.5G";
      CPUQuota = "150%";
      TasksMax = 512;
    };

    services.boot-health-check = {
      description = "Verify core server services before blessing boot entry";
      after = ["network-online.target" "sshd.service" "nginx.service"];
      wants = ["network-online.target" "sshd.service" "nginx.service"];
      before = ["boot-complete.target"];
      requiredBy = ["boot-complete.target"];
      restartIfChanged = false;
      stopIfChanged = false;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = bootHealthCheckScript;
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

  # M0 PoC & server baseline toolchain.
  environment.systemPackages = with pkgs; [
    age
    antigravity-cli
    bubblewrap
    claude-agent-acp
    claude-code
    context7-mcp
    direnv
    gh
    git
    gitlab-mcp
    gnome-keyring
    google-workspace-mcp
    libsecret
    mcp-nixos
    newsboat
    nodejs_22
    obsidian-headless
    rmapi
    slack-mcp-server
    tmux
  ];

  # Avoid pinning the ~220 MiB nixpkgs source tree and HTML/info manuals.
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

  # Compressed in-RAM swap prevents OOM kills during comin/coding builds on 8 GB RAM.
  zramSwap.enable = true;

  system = {
    nixos.label = systemArgs.hostname + ".niveri.dev";
  };
}
