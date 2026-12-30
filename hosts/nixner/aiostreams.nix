# Self-hosted AIOStreams Stremio addon (https://aiostreams.niveri.dev)
{config, ...}: let
  domain = "aiostreams.niveri.dev";
  port = 3000;

  proxy = extraConfig: {
    proxyPass = "http://127.0.0.1:${toString port}";
    proxyWebsockets = true;
    extraConfig =
      ''
        proxy_read_timeout 90s;
        proxy_send_timeout 90s;
      ''
      + extraConfig;
  };
in {
  age.secrets.aiostreams-env = {
    file = ../../secrets/aiostreams-env.age;
    owner = "root";
    mode = "0400";
  };

  # Distroless nodejs24 image runs as uid 0; persist SQLite DB and disk cache here.
  systemd.tmpfiles.rules = [
    "d /var/lib/aiostreams 0750 root root -"
  ];

  virtualisation.oci-containers.containers.aiostreams = {
    image = "ghcr.io/viren070/aiostreams:v2.39.4";
    # Host networking avoids Podman's aardvark-dns colliding with nixner's
    # authoritative bind on UDP :53; nixner's firewall blocks :3000 externally.
    extraOptions = ["--network=host"];
    volumes = ["/var/lib/aiostreams:/app/data"];
    environment = {
      BASE_URL = "https://${domain}";
      DATABASE_URI = "sqlite://./data/db.sqlite";
      NODE_ENV = "production";
      PORT = toString port;
      SETTINGS_REFRESH_INTERVAL = "0";
      AIOSTREAMS_AUTH_REQUIRED = "true";
      LOG_FORMAT = "json";
    };
    environmentFiles = [config.age.secrets.aiostreams-env.path];
  };

  # agenix keeps the path when a secret changes, so restart on content updates.
  systemd.services.podman-aiostreams.restartTriggers = [
    ../../secrets/aiostreams-env.age
  ];

  services.nginx = {
    appendHttpConfig = ''
      limit_req_zone $binary_remote_addr zone=aiostreams_auth:10m rate=10r/m;
    '';

    virtualHosts.${domain} = {
      enableACME = true;
      forceSSL = true;
      locations = {
        "/" = proxy "";
        "/login" = proxy ''
          limit_req zone=aiostreams_auth burst=20 nodelay;
          limit_req_status 429;
        '';
        "/api/v1/auth/" = proxy ''
          limit_req zone=aiostreams_auth burst=20 nodelay;
          limit_req_status 429;
        '';
        "/stremio/configure" = proxy ''
          limit_req zone=aiostreams_auth burst=20 nodelay;
          limit_req_status 429;
        '';
      };
    };
  };
}
