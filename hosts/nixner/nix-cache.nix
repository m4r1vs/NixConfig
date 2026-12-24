# Nix cache for our hosts, filled by CI: niks3 keeps the data in Cloud Storage
# and only the references in PostgreSQL. See nixos-modules/server/docs/NIX-CACHE.md
{
  config,
  inputs,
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
in {
  age.secrets = {
    nix-cache-s3-access-key = secret cfg.user ../../secrets/nix-cache-s3-access-key.age;
    nix-cache-s3-secret-key = secret cfg.user ../../secrets/nix-cache-s3-secret-key.age;
    nix-cache-api-token = secret cfg.user ../../secrets/nix-cache-api-token.age;
    nix-cache-signing-key = secret cfg.user ../../secrets/nix-cache-signing-key.age;
    nix-cache-htpasswd = secret config.services.nginx.user ../../secrets/nix-cache-htpasswd.age;
  };

  services.niks3 = {
    enable = true;
    package = packages.niks3;
    serverPackage = packages.niks3-server;

    # Created by gcp-nix-cache/apply.sh, which also sets the lifecycle rule for
    # unfinished uploads: the key of niks3 may not change the bucket itself.
    s3 = {
      endpoint = "storage.googleapis.com";
      region = "europe-west1";
      bucket = "nixner-nix-cache";
      accessKeyFile = config.age.secrets.nix-cache-s3-access-key.path;
      secretKeyFile = config.age.secrets.nix-cache-s3-secret-key.path;
    };
    abortIncompleteUploadsDays = 0;

    apiTokenFile = config.age.secrets.nix-cache-api-token.path;
    signKeyFiles = [config.age.secrets.nix-cache-signing-key.path];
    cacheUrl = "https://${domain}";
    serverUrl = "https://${domain}";

    # The bucket is private. Streaming through nixner is cheaper than letting
    # hosts download from Cloud Storage, so no redirectTTL.
    readProxy.enable = true;
    # niks3 stores whole closures. Behind cache.nixos.org (40), so that hosts
    # get public paths from there.
    priority = 50;

    # Only our build workflow on main may upload
    oidc.providers.github = {
      issuer = "https://token.actions.githubusercontent.com";
      audience = "https://${domain}";
      boundClaims = {
        repository = [repository];
        ref = ["refs/heads/main"];
        job_workflow_ref = ["${repository}/.github/workflows/build-host.yml@refs/heads/main"];
      };
      scopes = ["write"];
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

  # Not services.niks3.nginx: reads need our password. The token that niks3
  # would accept for them has admin rights, so hosts must not have it.
  services.nginx.virtualHosts.${domain} = {
    enableACME = true;
    forceSSL = true;
    # NARs are compressed already
    extraConfig = ''
      gzip off;
      brotli off;
    '';
    locations = {
      "/" =
        proxy ''
          proxy_set_header Authorization "";
          proxy_max_temp_file_size 0;
        ''
        // {basicAuthFile = config.age.secrets.nix-cache-htpasswd.path;};
      # niks3 checks the token itself. A push lists every object of the closure.
      "/api/" = proxy "client_max_body_size 128m;";
      "= /health" = proxy "";
      "= /metrics".return = "404";
    };
  };
}
