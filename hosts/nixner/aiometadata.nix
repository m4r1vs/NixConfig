# Self-hosted AIOMetadata Stremio addon (https://aiometadata.niveri.dev)
{config, ...}: let
  domain = "aiometadata.niveri.dev";
  port = 3232;
  redisPort = 6379;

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

  publicProxy = proxy "auth_basic off;\n";
in {
  age.secrets = {
    aiometadata-env = {
      file = ../../secrets/aiometadata-env.age;
      owner = "root";
      mode = "0400";
    };
    aiometadata-htpasswd = {
      file = ../../secrets/aiometadata-htpasswd.age;
      owner = config.services.nginx.user;
      mode = "0400";
    };
  };

  # Ephemeral RAM-bounded Redis cache (no disk persistence).
  services.redis.servers.aiometadata = {
    enable = true;
    bind = "127.0.0.1";
    port = redisPort;
    save = [];
    appendOnly = false;
    settings = {
      maxmemory = "256mb";
      maxmemory-policy = "allkeys-lru";
    };
  };

  # node:24-alpine container runs as uid 0; persist SQLite DB at /app/addon/data.
  systemd.tmpfiles.rules = [
    "d /var/lib/aiometadata 0750 root root -"
  ];

  virtualisation.oci-containers.containers.aiometadata = {
    image = "ghcr.io/cedya77/aiometadata:4.3.2";
    # Host networking lets the container reach localhost-only Redis without
    # opening a Podman bridge interface in the firewall; port 3232 is blocked
    # externally by nixner's firewall.
    extraOptions = ["--network=host"];
    volumes = ["/var/lib/aiometadata:/app/addon/data"];
    environment = {
      NODE_ENV = "production";
      PORT = toString port;
      HOST_NAME = "https://${domain}";
      DATABASE_URI = "sqlite://addon/data/db.sqlite";
      REDIS_URL = "redis://127.0.0.1:${toString redisPort}";
      LOG_LEVEL = "info";
      LOG_BUFFER_SIZE = "2000";
      # Nginx already applies gzip + brotli compression.
      RESPONSE_COMPRESSION_ENABLED = "false";
      # Keep memory & API usage lean on a single-user 4 GB VM; on-demand
      # requests are still cached in Redis (24h catalog / 7d meta).
      ENABLE_CACHE_WARMING = "false";
      MAL_WARMUP_ENABLED = "false";
      FANART_CLIENT_CACHE_MAX = "100";
      TMDB_SCRAPED_IMDB_CACHE_MAX = "2000";
      TZ = "Europe/Berlin";
    };
    environmentFiles = [config.age.secrets.aiometadata-env.path];
  };

  systemd.services.podman-aiometadata = {
    after = ["redis-aiometadata.service"];
    requires = ["redis-aiometadata.service"];
    restartTriggers = [../../secrets/aiometadata-env.age];
  };

  services.nginx = {
    appendHttpConfig = ''
      limit_req_zone $binary_remote_addr zone=aiometadata_auth:10m rate=10r/m;
    '';

    virtualHosts.${domain} = {
      enableACME = true;
      forceSSL = true;
      locations = {
        # Default: lock down /, /configure, /dashboard, /api/*, /stremio/*/configure,
        # /stremio/*/rating, OAuth endpoints, and /manifest.json behind Basic Auth
        # (in addition to in-app ADDON_PASSWORD and ADMIN_KEY).
        "/" = proxy ''
          auth_basic "AIOMetadata";
          auth_basic_user_file ${config.age.secrets.aiometadata-htpasswd.path};
          proxy_set_header Authorization "";
        '';

        "/api/config/" = proxy ''
          auth_basic "AIOMetadata";
          auth_basic_user_file ${config.age.secrets.aiometadata-htpasswd.path};
          proxy_set_header Authorization "";
          limit_req zone=aiometadata_auth burst=20 nodelay;
          limit_req_status 429;
        '';

        "/api/dashboard/auth/" = proxy ''
          auth_basic "AIOMetadata";
          auth_basic_user_file ${config.age.secrets.aiometadata-htpasswd.path};
          proxy_set_header Authorization "";
          limit_req zone=aiometadata_auth burst=15 nodelay;
          limit_req_status 429;
        '';

        # Public Stremio protocol endpoints (UUID/alias-scoped, no VPN or Basic Auth).
        # Explicitly excludes /stremio/<id>/configure and /stremio/<id>/rating.
        "~ ^/stremio/[^/]+(?:/[^/]+)?/(manifest\\.json|catalog/|meta/|stream/|subtitles/|watch_state/|playback/|player/|library/)" = publicProxy;

        # Public artwork & image proxy routes referenced inside Stremio responses
        # (signed via IMAGE_PROXY_SIGNING_SECRET).
        "^~ /poster/" = publicProxy;
        "^~ /logo/" = publicProxy;
        "^~ /background/" = publicProxy;
        "^~ /landscape/" = publicProxy;
        "^~ /poster-cache/" = publicProxy;
        "^~ /api/image/" = publicProxy;
        "= /logo.png" = publicProxy;
        "= /favicon.png" = publicProxy;
        "= /health/live" = publicProxy;
      };
    };
  };
}
