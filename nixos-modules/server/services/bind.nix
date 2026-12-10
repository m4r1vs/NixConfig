{
  lib,
  config,
  pkgs,
  ...
}:
with lib; let
  cfg = config.configured.server.services.bind;
  zoneDir = "/var/lib/bind/zones";

  zoneStoreFiles =
    mapAttrs (name: zone: pkgs.writeText "${name}.zone" zone.text) cfg.zones;

  defaultNotify =
    if cfg.defaultNotifyTargets != null
    then cfg.defaultNotifyTargets
    else cfg.defaultSlaves;

  allSlaves = unique (
    cfg.defaultSlaves
    ++ defaultNotify
    ++ concatLists (
      mapAttrsToList (
        _: zone:
          zone.slaves
          ++ (
            if zone.notifyTargets != null
            then zone.notifyTargets
            else []
          )
      )
      cfg.zones
    )
  );

  exemptList = unique (["127.0.0.1" "::1"] ++ cfg.exemptClients ++ allSlaves);

  zoneSubmodule = types.submodule {
    options = {
      text = mkOption {
        type = types.lines;
        description = "BIND zone file contents.";
      };
      slaves = mkOption {
        type = types.listOf types.singleLineStr;
        default = [];
        description = "Additional secondary DNS IPs allowed to AXFR (allow-transfer) for this zone.";
      };
      notifyTargets = mkOption {
        type = types.nullOr (types.listOf types.singleLineStr);
        default = null;
        description = "Additional secondary DNS IPs to send NOTIFY (also-notify) for this zone. Defaults to this zone's slaves when null.";
      };
      extraConfig = mkOption {
        type = types.lines;
        default = "";
        description = "Extra BIND directives appended to this zone block.";
      };
    };
  };
in {
  options.configured.server.services.bind = {
    enable = mkEnableOption "Enable hardened authoritative BIND DNS server.";

    ipv4Only = mkOption {
      type = types.bool;
      default = false;
      description = "Run BIND on IPv4 only (disable IPv6 listeners).";
    };

    defaultSlaves = mkOption {
      type = types.listOf types.singleLineStr;
      default = [];
      description = "Secondary DNS IPs allowed to AXFR (allow-transfer) for every zone.";
    };

    defaultNotifyTargets = mkOption {
      type = types.nullOr (types.listOf types.singleLineStr);
      default = null;
      description = "Secondary DNS IPs to send NOTIFY (also-notify) for every zone. Defaults to defaultSlaves when null.";
    };

    exemptClients = mkOption {
      type = types.listOf types.singleLineStr;
      default = [];
      description = "Client IPs/CIDRs exempt from BIND response rate limiting and fail2ban DNS jails.";
    };

    fail2ban.enable = mkOption {
      type = types.bool;
      default = true;
      description = "Ban persistent scanners triggering BIND refused/security logs on port 53.";
    };

    queryLog.enable = mkEnableOption "Log incoming DNS queries to syslog/journald.";

    zones = mkOption {
      type = types.attrsOf zoneSubmodule;
      default = {};
      description = "Authoritative primary DNS zones keyed by domain name.";
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.zones != {};
        message = "configured.server.services.bind.zones must define at least one zone.";
      }
    ];

    # BIND is strictly authoritative (recursion no); keep host outbound DNS on DHCP/upstream.
    networking = {
      resolvconf.useLocalResolver = false;
      firewall = {
        allowedTCPPorts = [53];
        allowedUDPPorts = [53];
      };
    };

    systemd = {
      tmpfiles.rules = [
        "d /var/lib/bind 0750 named named -"
        "d ${zoneDir} 0750 named named -"
      ];

      # Wait for network-online.target so DHCP-assigned addresses and routes are up
      # before named sends initial NOTIFY packets to secondaries.
      # preStart runs as User = named; copy declarative zones into the writable
      # zoneDir (kept writable for future RFC2136/ACME journals).
      services = {
        bind = {
          after = ["network-online.target"];
          wants = ["network-online.target"];
          preStart = mkBefore (
            concatStringsSep "\n" (
              mapAttrsToList (name: storeFile: ''
                install -m 0644 ${storeFile} ${zoneDir}/${name}.zone
              '')
              zoneStoreFiles
            )
          );
        };

        fail2ban = mkIf cfg.fail2ban.enable {
          restartTriggers = [config.environment.etc."fail2ban/filter.d/named-refused.local".source];
        };
      };
    };

    services.bind = {
      enable = true;
      inherit (cfg) ipv4Only;
      listenOn = ["any"];
      listenOnIpv6 =
        if cfg.ipv4Only
        then ["none"]
        else ["any"];
      cacheNetworks = ["none"];
      forwarders = [];

      # Substitute writable /var/lib/bind/zones/*.zone with pure store paths so
      # named-checkconf -z validates every zone at Nix build time.
      preCheckConfig = concatStringsSep "\n" (
        mapAttrsToList (name: storeFile: ''
          substituteInPlace $target --replace-fail '"${zoneDir}/${name}.zone"' '"${storeFile}"'
        '')
        zoneStoreFiles
      );

      extraOptions = ''
        recursion no;
        allow-recursion { none; };
        allow-transfer { none; };
        minimal-responses yes;
        minimal-any yes;
        edns-udp-size 1232;
        max-udp-size 1232;
        tcp-clients 50;
        version "none";
        hostname none;
        server-id none;
        notify yes;

        rate-limit {
          responses-per-second 10;
          errors-per-second 5;
          nxdomains-per-second 5;
          referrals-per-second 5;
          nodata-per-second 5;
          all-per-second 30;
          window 15;
          slip 2;
          qps-scale 250;
          exempt-clients { ${concatMapStringsSep " " (ip: "${ip};") exemptList} };
        };
      '';

      extraConfig = ''
        logging {
          channel security_syslog {
            syslog daemon;
            severity info;
            print-category yes;
            print-severity yes;
          };
          category security { security_syslog; };
          category rate-limit { security_syslog; };
          ${optionalString cfg.queryLog.enable "category queries { security_syslog; };"}
        };
      '';

      zones =
        mapAttrs (name: zone: let
          zoneSlaves = unique (cfg.defaultSlaves ++ zone.slaves);
          zoneNotify = unique (
            defaultNotify
            ++ (
              if zone.notifyTargets != null
              then zone.notifyTargets
              else zone.slaves
            )
          );
        in {
          master = true;
          file = "${zoneDir}/${name}.zone";
          slaves = zoneSlaves;
          extraConfig = ''
            // Trigger named reload when declarative zone changes: ${zoneStoreFiles.${name}}
            ${optionalString (zoneNotify != []) "also-notify { ${concatMapStringsSep " " (ip: "${ip};") zoneNotify} };"}
            ${zone.extraConfig}
          '';
        })
        cfg.zones;
    };

    environment.etc."fail2ban/filter.d/named-refused.local" = mkIf cfg.fail2ban.enable {
      text = ''
        [Definition]
        # BIND 9.20 logs non-authoritative refused queries as
        # "query failed (REFUSED) for <qname>/<class>/<type> at query.c:<line>"
        # without the trailing "denied" / "(NOTAUTH)" required by stock prefregex.
        prefregex = ^%(__line_prefix)s(?:(?:error|info):\s*)?client(?: @\S*)? <HOST>#\S+(?: \([\S.]+\))?: <F-CONTENT>.+</F-CONTENT>\s*$

        failregex = ^(?:view (?:internal|external): )?query(?: \(cache\))? .+\s(?:denied(?: \([^\)]*\))?|\(NOTAUTH\))$
                    ^zone transfer .+\s(?:denied(?: \([^\)]*\))?|\(NOTAUTH\))$
                    ^bad zone transfer request: '\S+/IN': non-authoritative zone\s(?:denied(?: \([^\)]*\))?|\(NOTAUTH\))$
                    ^(?:view (?:internal|external): )?query failed \(REFUSED\) for \S+
      '';
    };

    services.fail2ban = mkIf cfg.fail2ban.enable {
      bantime-increment = {
        enable = true;
        maxtime = "168h";
      };
      jails = let
        mkDnsJail = protocol: {
          enabled = true;
          # Pass filter inside settings to avoid nixpkgs' fail2ban.nix `builtins.isString lib.filter` bug.
          settings = {
            filter = "named-refused";
            backend = "systemd";
            journalmatch = "_SYSTEMD_UNIT=bind.service";
            port = "53";
            inherit protocol;
            maxretry = 5;
            findtime = "5m";
            bantime = "1h";
            ignoreip = concatStringsSep " " exemptList;
          };
        };
      in {
        named-refused-udp = mkDnsJail "udp";
        named-refused-tcp = mkDnsJail "tcp";
      };
    };
  };
}
