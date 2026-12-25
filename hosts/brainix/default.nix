{
  config,
  lib,
  pkgs,
  systemArgs,
  ...
}: let
  hasGeminiKey = builtins.pathExists ../../secrets/gemini-api-key.age;
  hcBin = "${config.services.hey-computer.package}/bin/hey-computer";

  hcSshConfigFile = pkgs.writeText "hey-computer-ssh-config" ''
    Host gitlab.tools.meetovo.dev
      HostName 10.233.1.2
      Port 2222
  '';

  hcSpotifyAppConfigFile = pkgs.writeText "hey-computer-spotify-player-app.toml" ''
    client_id = "d420a117a32841c2b3474932e49fb54b"
    login_redirect_uri = "http://127.0.0.1:8989/login"
    enable_streaming = "Never"

    [device]
    name = "brainix"
  '';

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

    for unit in nix-optimise.service nh-clean.service hey-computer-backup.service; do
      if ${pkgs.systemd}/bin/systemctl is-active --quiet "$unit"; then
        echo "$unit is active; deferring reboot."
        exit 0
      fi
    done

    if ${pkgs.systemd}/bin/systemctl list-units --state=activating,active --no-legend 'acme-order-renew-*.service' | grep -q .; then
      echo "An ACME renewal is active; deferring reboot."
      exit 0
    fi

    # M6 D5: defer whenever any coding sandbox scope, bwrap child, or git mirror prep is active.
    if ${pkgs.systemd}/bin/systemctl list-units --state=activating,active --no-legend 'hc-sandbox*.scope' | grep -q . \
      || ${pkgs.procps}/bin/pgrep -u hc-sandbox -x 'bwrap|git' >/dev/null 2>&1; then
      echo "Active hc-sandbox coding workload detected; deferring reboot."
      exit 0
    fi

    # M6 D5: defer whenever hey-computer reports active/queued/running work.
    if [ -S /run/hey-computer/hey-computer.sock ]; then
      if hc_status=$(${pkgs.coreutils}/bin/timeout 10s ${hcBin} --socket /run/hey-computer/hey-computer.sock status --json 2>/dev/null); then
        hc_busy=$(printf '%s' "$hc_status" | ${pkgs.jq}/bin/jq -r '
          ((.active_threads // []) | length) > 0
          or (.queued_threads // 0) > 0
          or ((.running_schedules // []) | length) > 0
          or (.speaking // false) == true
        ' 2>/dev/null || echo "false")
        if [ "$hc_busy" = "true" ]; then
          echo "hey-computer reports active/queued/running work; deferring reboot."
          exit 0
        fi
      fi
    fi

    # M6 D5: defer whenever active-work.lock holds a live PID.
    if [ -f /run/hey-computer/active-work.lock ]; then
      lock_pid=$(${pkgs.coreutils}/bin/head -n 1 /run/hey-computer/active-work.lock 2>/dev/null | ${pkgs.coreutils}/bin/tr -dc '0-9' || true)
      if [ -n "$lock_pid" ] && kill -0 "$lock_pid" 2>/dev/null; then
        echo "hey-computer active-work.lock holds live PID $lock_pid; deferring reboot."
        exit 0
      fi
    fi

    echo "Kernel/initrd drift detected and system is idle; initiating scheduled reboot."
    exec ${pkgs.systemd}/bin/systemctl reboot
  '';
in {
  # Temporary, to measure how long a deployment takes
  environment.etc."nix-cache-benchmark".text = "2";

  imports = [
    ./alerting.nix
    ./backup.nix
    ./disks.nix
    ./hardware-configuration.nix
    ./hey-computer.nix
  ];

  services = {
    comin = {
      enable = true;
      allowForcePushMain = true;
      buildTimeout = 3600;
      exporter.listen_address = "127.0.0.1";
      remotes = [
        {
          name = "origin";
          url = "https://github.com/m4r1vs/NixConfig.git";
          # Moved by CI once the closure is in our cache (.github/workflows/build.yml)
          branches.main.name = "deploy-brainix";
          poller.period = 15;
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

    # Edge Nginx base configuration. `services.hey-computer.nginx` adds the
    # `api.hc.niveri.dev` (mandatory mTLS) and `hc.niveri.dev` (Passkey-gated
    # connections dashboard) vhosts with strict `X-Forwarded-For $remote_addr` (so keep
    # `recommendedProxySettings = false` to avoid emitting `$proxy_add_x_forwarded_for`).
    nginx = {
      enable = true;
      enableReload = true;
      logError = "stderr info";
      recommendedOptimisation = true;
      recommendedProxySettings = false;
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

  configured = {
    nixCache.enable = true;
    geminiKeyProxy = lib.mkIf hasGeminiKey {
      enable = true;
      keyFile = config.age.secrets.gemini-api-key.path;
    };

    server = {
      enable = true;
      services = {
        netbird-gitlab = {
          enable = true;
          authHelper = {
            enable = true;
            group = "hey-computer";
          };
        };
        hey-computer-proactive.enable = true;
      };
    };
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

  systemd = {
    settings.Manager.RuntimeWatchdogSec = "60s";

    tmpfiles.rules = [
      "d /var/lib/hey-computer/.ssh 0700 hey-computer hey-computer -"
      "d /var/lib/hey-computer/.config/spotify-player 0700 hey-computer hey-computer -"
      "d /var/lib/hey-computer/.cache 0700 hey-computer hey-computer -"
      "d /var/lib/hey-computer/.cache/spotify-player 0700 hey-computer hey-computer -"
    ];

    services = {
      # Route Git SSH for gitlab.tools.meetovo.dev through the isolated
      # `containers.nb-gitlab` SNI/SSH proxy (10.233.1.2:2222).
      hey-computer-ssh-config = {
        description = "Install hey-computer SSH config for isolated GitLab proxy";
        before = ["hey-computer.service"];
        wantedBy = ["multi-user.target"];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${pkgs.coreutils}/bin/install -m 0600 -o hey-computer -g hey-computer ${hcSshConfigFile} /var/lib/hey-computer/.ssh/config";
        };
      };

      # Declaratively install headless spotify-player app.toml (`ncspot` client ID,
      # `enable_streaming = "Never"`, loopback callback on :8989).
      hey-computer-spotify-config = {
        description = "Install hey-computer headless spotify-player app.toml";
        before = ["hey-computer.service"];
        wantedBy = ["multi-user.target"];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStartPre = "${pkgs.coreutils}/bin/install -d -m 0700 -o hey-computer -g hey-computer /var/lib/hey-computer/.config /var/lib/hey-computer/.config/spotify-player /var/lib/hey-computer/.cache /var/lib/hey-computer/.cache/spotify-player";
          ExecStart = "${pkgs.coreutils}/bin/install -m 0600 -o hey-computer -g hey-computer ${hcSpotifyAppConfigFile} /var/lib/hey-computer/.config/spotify-player/app.toml";
        };
      };

      boot-health-check = {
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

      auto-reboot-if-needed = {
        description = "Reboot into newly deployed kernel/initrd during nightly window if idle";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = autoRebootScript;
        };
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

  # Centralized hey-computer server toolchain & diagnostics.
  environment.systemPackages = with pkgs; [
    age
    antigravity-cli
    bubblewrap
    claude-agent-acp
    claude-code
    context7-mcp
    defuddle
    direnv
    gh
    git
    gitlab-mcp
    gnome-keyring
    golazo
    google-workspace-mcp
    jq
    libsecret
    mcp-nixos
    newsboat
    nodejs_22
    poppler-utils
    rmapi
    signal-cli
    slack-mcp-server
    spotify-player
    sqlite
    tmux
    yt-dlp
    zstd
  ];

  # Keep unattended comin builds gentle on 2 vCPUs so live services never thrash.
  nix.settings.max-jobs = 1;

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
