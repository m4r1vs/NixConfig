{
  lib,
  config,
  pkgs,
  ...
}:
with lib; let
  cfg = config.configured.server.services.bun-sites;
  profilesDir = "/nix/var/nix/profiles/sites";

  mkDeployWrapper = name: site:
    pkgs.writeShellScript "deploy-site-${name}" ''
      set -euo pipefail
      cmd="''${SSH_ORIGINAL_COMMAND:-}"

      case "$cmd" in
        "nix-daemon --stdio")
          exec ${config.nix.package}/bin/nix-daemon --stdio
          ;;
        "nix-store --serve --write")
          exec ${config.nix.package}/bin/nix-store --serve --write
          ;;
        "activate "*)
          store_path="''${cmd#activate }"
          if [[ ! "$store_path" =~ ^/nix/store/[0-9a-z]{32}-[A-Za-z0-9._+-]+$ ]]; then
            echo "Invalid store path: $store_path" >&2
            exit 1
          fi
          if [ ! -x "$store_path/bin/${site.binary}" ]; then
            echo "Missing executable $store_path/bin/${site.binary}" >&2
            exit 1
          fi
          ${config.nix.package}/bin/nix-env -p "${profilesDir}/${name}" --set "$store_path"
          ${config.nix.package}/bin/nix-env -p "${profilesDir}/${name}" --delete-generations +2 || true
          exec /run/wrappers/bin/sudo /run/current-system/sw/bin/systemctl restart "site-${name}.service"
          ;;
        *)
          echo "Forbidden command" >&2
          exit 1
          ;;
      esac
    '';

  siteSubmodule = {name, ...}: {
    options = {
      domain = mkOption {
        type = types.singleLineStr;
        description = "Primary domain serving the site.";
      };
      redirectDomains = mkOption {
        type = types.listOf types.singleLineStr;
        default = [];
        description = "Domains that 301-redirect to `https://<domain>`.";
      };
      binary = mkOption {
        type = types.singleLineStr;
        default = name;
        description = "Executable name under `<store-path>/bin/`.";
      };
      user = mkOption {
        type = types.nullOr types.singleLineStr;
        default = null;
        description = "Static system user/group to run as (uses DynamicUser when null).";
      };
      environment = mkOption {
        type = types.attrsOf types.str;
        default = {};
        description = "Additional environment variables passed to the service.";
      };
      environmentFiles = mkOption {
        type = types.listOf types.path;
        default = [];
        description = "Files with secret environment variables, read by systemd as root.";
      };
      after = mkOption {
        type = types.listOf types.singleLineStr;
        default = [];
        description = "Additional systemd units this site starts after.";
      };
      requires = mkOption {
        type = types.listOf types.singleLineStr;
        default = [];
        description = "Additional systemd units this site requires.";
      };
      timeoutStopSec = mkOption {
        type = types.singleLineStr;
        default = "10s";
        description = "Maximum time systemd waits for graceful SIGTERM shutdown before SIGKILL.";
      };
      sshDeployKeys = mkOption {
        type = types.listOf types.singleLineStr;
        default = [];
        description = "SSH public keys allowed to push closures and activate this site.";
      };
    };
  };
in {
  options.configured.server.services.bun-sites = {
    enable = mkEnableOption "Nginx + systemd hosting for push-deployed Bun/SvelteKit Nix sites.";
    acmeEmail = mkOption {
      type = types.singleLineStr;
      default = "marius.niveri@gmail.com";
      description = "Email address for Let's Encrypt ACME registration.";
    };
    sites = mkOption {
      type = types.attrsOf (types.submodule siteSubmodule);
      default = {};
      description = "Bun/SvelteKit sites managed by push-deploy.";
    };
  };

  config = mkIf cfg.enable {
    nix.settings.trusted-users = ["deploy"];

    users.groups.deploy = {};
    users.users.deploy = {
      isSystemUser = true;
      group = "deploy";
      home = "/var/lib/deploy";
      createHome = true;
      shell = pkgs.bash;
      openssh.authorizedKeys.keys = concatLists (
        mapAttrsToList (
          name: site:
            map (key: ''restrict,command="${mkDeployWrapper name site}" ${key}'') site.sshDeployKeys
        )
        cfg.sites
      );
    };

    systemd.tmpfiles.rules = [
      "d ${profilesDir} 0755 deploy deploy -"
    ];

    security.sudo.extraRules = [
      {
        users = ["deploy"];
        commands =
          mapAttrsToList (name: _: {
            command = "/run/current-system/sw/bin/systemctl restart site-${name}.service";
            options = ["NOPASSWD"];
          })
          cfg.sites;
      }
    ];

    systemd.services = mapAttrs' (name: site:
      nameValuePair "site-${name}" {
        description = "Bun SvelteKit site (${site.domain})";
        after = ["network.target"] ++ site.after;
        inherit (site) requires;
        wantedBy = ["multi-user.target"];
        unitConfig.ConditionPathExists = "${profilesDir}/${name}/bin/${site.binary}";
        environment =
          {
            NODE_ENV = "production";
            ORIGIN = "https://${site.domain}";
            SOCKET_PATH = "/run/site-${name}/server.sock";
          }
          // site.environment;
        serviceConfig =
          {
            ExecStart = "${profilesDir}/${name}/bin/${site.binary}";
            EnvironmentFile = site.environmentFiles;
            Restart = "always";
            RestartSec = "2s";
            TimeoutStopSec = site.timeoutStopSec;
            RuntimeDirectory = "site-${name}";
            RuntimeDirectoryMode = "0755";
            UMask = "0000";
            PrivateTmp = true;
            ProtectHome = true;
            NoNewPrivileges = true;
            ProtectSystem = "strict";
          }
          // (
            if site.user == null
            then {DynamicUser = true;}
            else {
              User = site.user;
              Group = site.user;
            }
          );
      })
    cfg.sites;

    networking.firewall.allowedTCPPorts = [80 443];

    security.acme = {
      acceptTerms = true;
      defaults.email = cfg.acmeEmail;
    };

    services.nginx = {
      enable = true;
      enableReload = true;
      logError = "stderr info";
      additionalModules = [pkgs.nginxModules.brotli];
      commonHttpConfig = ''
        log_format detailed '$remote_addr - $remote_user [$time_local] "$request" '
                            '$status $body_bytes_sent "$http_referer" "$http_user_agent" '
                            'host="$host" rt=$request_time urt="$upstream_response_time" '
                            'ust="$upstream_status" ssl="$ssl_protocol/$ssl_cipher"';
        access_log /var/log/nginx/access.log detailed;
        brotli on;
        brotli_static on;
        brotli_types *;
        proxy_buffer_size 16k;
        proxy_buffers 16 64k;
        proxy_busy_buffers_size 128k;
      '';
      recommendedOptimisation = true;
      recommendedProxySettings = true;
      recommendedTlsSettings = true;
      recommendedGzipSettings = true;

      virtualHosts = mkMerge (
        [
          {
            "_" = {
              default = true;
              rejectSSL = true;
              locations."/".return = "444";
            };
          }
        ]
        ++ concatLists (
          mapAttrsToList (
            name: site:
              [
                {
                  "${site.domain}" = {
                    forceSSL = true;
                    enableACME = true;
                    locations."/" = {
                      proxyPass = "http://unix:/run/site-${name}/server.sock";
                      proxyWebsockets = true;
                    };
                  };
                }
              ]
              ++ map (redir: {
                "${redir}" = {
                  forceSSL = true;
                  enableACME = true;
                  globalRedirect = site.domain;
                };
              })
              site.redirectDomains
          )
          cfg.sites
        )
      );
    };

    # Align nginx log rotation with journald's 30-day retention (NixOS defaults to 26 weeks).
    services.logrotate.settings.nginx = {
      frequency = "daily";
      rotate = 30;
      maxsize = "100M";
    };
  };
}
