# Nix cache for our hosts, filled by CI: niks3 keeps the data in Cloudflare
# R2 and only the references in PostgreSQL. See nixos-modules/server/docs/NIX-CACHE.md
{
  config,
  inputs,
  lib,
  pkgs,
  systemArgs,
  ...
}: let
  domain = "nix-cache.niveri.dev";
  repository = "m4r1vs/NixConfig";
  cfg = config.services.niks3;
  packages = inputs.niks3.packages.${systemArgs.system};

  secret = owner: file: {
    inherit file owner;
    mode = "0400";
  };
  proxy = extraConfig: {
    proxyPass = "http://${cfg.httpAddr}";
    extraConfig =
      ''
        proxy_connect_timeout 10s;
        proxy_send_timeout 300s;
        proxy_read_timeout 300s;
      ''
      + extraConfig;
  };

  # Fails above the limit, which raises an alert (./alerting.nix). R2 bills by
  # size and has no limit of its own.
  sizeCheck = pkgs.writeShellApplication {
    name = "nix-cache-size-check";
    runtimeInputs = [pkgs.coreutils pkgs.curl pkgs.gawk pkgs.gnugrep pkgs.gnused];
    text = ''
      limit_gib=150
      total=0
      objects=0
      token=""
      while :; do
        query=(--data-urlencode "list-type=2")
        if [ -n "$token" ]; then
          query=(--data-urlencode "continuation-token=$token" "''${query[@]}")
        fi
        page=$(curl -fsS --retry 3 --max-time 60 --get "''${query[@]}" \
          --aws-sigv4 "aws:amz:${cfg.s3.region}:s3" \
          --config <(printf 'user = "%s:%s"' "$(cat ${cfg.s3.accessKeyFile})" "$(cat ${cfg.s3.secretKeyFile})") \
          "https://${cfg.s3.endpoint}/${cfg.s3.bucket}")
        read -r count bytes < <(grep -o '<Size>[0-9]*' <<<"$page" | awk -F'>' '{n++; s+=$2} END {printf "%d %.0f\n", n, s}')
        objects=$((objects + count))
        total=$((total + bytes))
        token=$(sed -n 's|.*<NextContinuationToken>\([^<]*\)</NextContinuationToken>.*|\1|p' <<<"$page")
        [ -n "$token" ] || break
      done
      echo "$((total / 1073741824)) GiB in $objects objects, limit $limit_gib GiB"
      [ "$total" -le $((limit_gib * 1073741824)) ]
    '';
  };
in {
  age.secrets = {
    nix-cache-s3-access-key = secret cfg.user ../../secrets/nix-cache-s3-access-key.age;
    nix-cache-s3-secret-key = secret cfg.user ../../secrets/nix-cache-s3-secret-key.age;
    nix-cache-api-token = secret cfg.user ../../secrets/nix-cache-api-token.age;
    nix-cache-signing-key = secret cfg.user ../../secrets/nix-cache-signing-key.age;
    nix-cache-htpasswd = secret config.services.nginx.user ../../secrets/nix-cache-htpasswd.age;
    nix-cache-htpasswd-yannix = secret config.services.nginx.user ../../secrets/nix-cache-htpasswd-yannix.age;
  };

  services.niks3 = {
    enable = true;
    package = packages.niks3;
    serverPackage = packages.niks3-server;

    # R2 because it does not charge for downloads, unlike Cloud Storage. The key
    # may only read and write objects in this bucket, so R2's own default rule
    # removes unfinished uploads.
    s3 = {
      endpoint = "666a97aea7fd5ae782cbff7ca7f16697.r2.cloudflarestorage.com";
      region = "auto";
      bucket = "nix-cache";
      accessKeyFile = config.age.secrets.nix-cache-s3-access-key.path;
      secretKeyFile = config.age.secrets.nix-cache-s3-secret-key.path;
    };
    abortIncompleteUploadsDays = 0;

    apiTokenFile = config.age.secrets.nix-cache-api-token.path;
    signKeyFiles = [config.age.secrets.nix-cache-signing-key.path];
    cacheUrl = "https://${domain}";
    serverUrl = "https://${domain}";

    # The bucket is private: whoever has the password gets a link to R2 that is
    # valid this long, so that the traffic does not leave through nixner.
    readProxy = {
      enable = true;
      redirectTTL = "15m";
    };
    # niks3 stores whole closures. Behind cache.nixos.org (40), so that hosts
    # get public paths from there.
    priority = 50;

    # Only our build workflows on main may upload
    oidc.providers.github = {
      issuer = "https://token.actions.githubusercontent.com";
      audience = "https://${domain}";
      rules = [
        {
          boundClaims = {
            repository = [repository];
            ref = ["refs/heads/main"];
            job_workflow_ref = ["${repository}/.github/workflows/build-host.yml@refs/heads/main"];
          };
          scopes = ["write"];
          # Reserves every name, so that others only get those of their own rule
          pins = ["*"];
        }
        # yannix lives in another repository, whose workflow has to call ours.
        # That one decides what is uploaded, not the repository that calls it.
        {
          boundClaims = {
            repository = ["tjarkosharko/linuxpad"];
            ref = ["refs/heads/main"];
            job_workflow_ref = ["${repository}/.github/workflows/build-yannix.yml@refs/heads/main"];
            runner_environment = ["github-hosted"];
          };
          scopes = ["write"];
          pins = ["yannix"];
        }
      ];
    };

    # CI pins the current closure of every host, so this only removes old ones
    gc = {
      olderThan = "168h";
      schedule = "*-*-* 05:15:00";
    };
  };

  # agenix keeps the path when a secret changes, so restart on the content
  systemd.services.niks3.restartTriggers = [
    ../../secrets/nix-cache-s3-access-key.age
    ../../secrets/nix-cache-s3-secret-key.age
    ../../secrets/nix-cache-api-token.age
    ../../secrets/nix-cache-signing-key.age
  ];

  systemd.services.nix-cache-size-check = {
    description = "Check the size of the Nix cache bucket";
    after = ["network-online.target"];
    wants = ["network-online.target"];
    startAt = "*-*-* 06:30:00";
    serviceConfig = {
      Type = "oneshot";
      User = cfg.user;
      ExecStart = lib.getExe sizeCheck;
    };
  };

  services.nginx = {
    # Several builds at once open more connections than the default of 512 per
    # worker, and nginx then answers with an error. Each one to niks3 is a second
    # connection, and a worker may only open 1024 files by default.
    eventsConfig = "worker_connections 4096;";
    appendConfig = "worker_rlimit_nofile 16384;";

    # yannix has a login of its own, to revoke it without changing our hosts
    appendHttpConfig = ''
      map $remote_user $nix_cache_htpasswd {
        default ${config.age.secrets.nix-cache-htpasswd.path};
        yannix ${config.age.secrets.nix-cache-htpasswd-yannix.path};
      }
    '';

    # Not services.niks3.nginx: reads need our password. The token that niks3
    # would accept for them has admin rights, so hosts must not have it.
    virtualHosts.${domain} = {
      enableACME = true;
      forceSSL = true;
      # NARs are compressed already
      extraConfig = ''
        gzip off;
        brotli off;
      '';
      locations = {
        "/" = proxy ''
          auth_basic "Nix cache";
          auth_basic_user_file $nix_cache_htpasswd;
          proxy_set_header Authorization "";
          proxy_max_temp_file_size 0;
        '';
        # niks3 checks the token itself. A push lists every object of the closure.
        "/api/" = proxy "client_max_body_size 128m;";
        "= /health" = proxy "";
        "= /metrics".return = "404";
      };
    };
  };
}
