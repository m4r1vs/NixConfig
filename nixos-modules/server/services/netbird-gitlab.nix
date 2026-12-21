{
  lib,
  config,
  pkgs,
  ...
}:
with lib; let
  cfg = config.configured.server.services.netbird-gitlab;
  escapedGitlabHost = escapeRegex cfg.gitlabHost;
in {
  options.configured.server.services.netbird-gitlab = {
    enable = mkEnableOption "isolated NetBird container exposing strictly GitLab HTTPS (443) and Git SSH";

    managementUrl = mkOption {
      type = types.singleLineStr;
      default = "https://netbird.meetovo.dev";
      description = "NetBird management server URL.";
    };

    gitlabHost = mkOption {
      type = types.singleLineStr;
      default = "gitlab.tools.meetovo.dev";
      description = "GitLab hostname allowlisted through the container proxy (exact match plus subdomains).";
    };

    hostAddress = mkOption {
      type = types.singleLineStr;
      default = "10.233.1.1";
      description = "Host-side IPv4 address of the container veth link.";
    };

    localAddress = mkOption {
      type = types.singleLineStr;
      default = "10.233.1.2";
      description = "Container-side IPv4 address of the veth link (where the allowlisted proxy listens).";
    };

    externalInterface = mkOption {
      type = types.singleLineStr;
      default = "ens4";
      description = "Host external network interface used for outbound container NAT.";
    };

    sshProxyPort = mkOption {
      type = types.port;
      default = 2222;
      description = "Container TCP port forwarding Git SSH strictly to `<gitlabHost>:22`.";
    };
  };

  config = mkIf cfg.enable {
    # Outbound NAT solely for the isolated container veth (`ve-nb-gitlab` is
    # 12 chars, staying safely under Linux's 15-character IFNAMSIZ limit).
    networking = {
      nat = {
        enable = true;
        internalInterfaces = ["ve-nb-gitlab"];
        inherit (cfg) externalInterface;
      };

      # Resolve the GitLab hostname directly to the SNI-enforced TLS passthrough
      # proxy inside the container so the host never receives NetBird L3 routes.
      hosts.${cfg.localAddress} = [cfg.gitlabHost];
    };

    containers.nb-gitlab = {
      autoStart = true;
      privateNetwork = true;
      inherit (cfg) hostAddress localAddress;
      enableTun = true;
      additionalCapabilities = ["CAP_NET_ADMIN"];

      config = {
        nixpkgs.pkgs = pkgs;
        boot.kernel.sysctl."net.ipv4.ip_forward" = 0;

        networking = {
          useHostResolvConf = false;
          firewall = {
            enable = true;
            # Allow only the host veth endpoint to reach the SNI HTTPS and Git SSH proxies.
            # Note: `containers.nb-gitlab` uses the default iptables firewall backend
            # (`networking.nftables.enable = false`), so use `extraCommands` rather than
            # the nftables-only `extraInputRules`. `nixos-fw` is flushed on every reload.
            extraCommands = ''
              iptables -w -A nixos-fw -i eth0 -s ${cfg.hostAddress} -p tcp --dport 443 -j nixos-fw-accept
              iptables -w -A nixos-fw -i eth0 -s ${cfg.hostAddress} -p tcp --dport ${toString cfg.sshProxyPort} -j nixos-fw-accept
            '';
          };
        };

        services = {
          resolved.enable = true;

          netbird = {
            enable = true;
            ui.enable = false;
            clients.default.environment.NB_MANAGEMENT_URL = cfg.managementUrl;
          };

          nginx = {
            enable = true;
            recommendedOptimisation = false;
            recommendedProxySettings = false;
            recommendedTlsSettings = false;
            recommendedGzipSettings = false;
            virtualHosts = {};
            streamConfig = ''
              resolver 127.0.0.53 valid=30s ipv6=off;

              map $ssl_preread_server_name $gitlab_https_upstream {
                ~^([a-zA-Z0-9-]+\.)*${escapedGitlabHost}$ $ssl_preread_server_name:443;
                default "";
              }

              map $remote_addr $gitlab_ssh_upstream {
                default "${cfg.gitlabHost}:22";
              }

              server {
                listen ${cfg.localAddress}:443;
                ssl_preread on;
                proxy_pass $gitlab_https_upstream;
                proxy_connect_timeout 10s;
                proxy_timeout 300s;
              }

              server {
                listen ${cfg.localAddress}:${toString cfg.sshProxyPort};
                proxy_pass $gitlab_ssh_upstream;
                proxy_connect_timeout 10s;
                proxy_timeout 600s;
              }
            '';
          };
        };

        systemd.services.nginx = {
          after = ["systemd-resolved.service" "netbird.service"];
          wants = ["systemd-resolved.service"];
        };

        system.stateVersion = "26.11";
      };
    };
  };
}
