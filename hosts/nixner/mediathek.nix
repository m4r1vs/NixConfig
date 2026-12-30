# Self-hosted German ÖRR Mediathek Stremio addon (https://mediathek.niveri.dev)
# Bridges MediathekViewWeb (ARD, ZDF, ARTE.DE) via ghcr.io/tuschla/mediathekview-2-stremio.
{config, ...}: let
  domain = "mediathek.niveri.dev";
  port = 7000;
in {
  age.secrets = {
    mediathek-env = {
      file = ../../secrets/mediathek-env.age;
      owner = "root";
      mode = "0400";
    };
    mediathek-nginx = {
      file = ../../secrets/mediathek-nginx.age;
      # Place symlink in a nginx-owned directory so nginx can glob *.conf
      # (build-time `nginx -t` needs a glob, while /run/agenix itself is 0751).
      path = "/run/nginx-mediathek/location.conf";
      owner = config.services.nginx.user;
      inherit (config.services.nginx) group;
      mode = "0400";
    };
  };

  systemd.tmpfiles.rules = [
    "d /run/nginx-mediathek 0750 ${config.services.nginx.user} ${config.services.nginx.group} -"
  ];

  virtualisation.oci-containers.containers.mediathek = {
    image = "ghcr.io/tuschla/mediathekview-2-stremio@sha256:46dcee298e1c4f38fd75929b48f6c4fe26dd5722099149484adc9746739b541a";
    # Host networking avoids Podman's aardvark-dns colliding with nixner's
    # authoritative bind on UDP :53; HOST=127.0.0.1 keeps :7000 loopback-only.
    extraOptions = [
      "--network=host"
      "--read-only"
      "--cap-drop=ALL"
      "--security-opt=no-new-privileges"
    ];
    environment = {
      HOST = "127.0.0.1";
      PORT = toString port;
      # Include all ARD regional broadcasters, 3sat, ZDF sub-channels, PHOENIX & Funk
      # because MediathekViewWeb deduplicates cross-posted ARD/ZDF items onto one channel.
      CHANNELS = "ARD,ZDF,ARTE.DE,3Sat,NDR,WDR,BR,SWR,MDR,RBB,HR,SR,ONE,ARD-alpha,ZDFneo,ZDFinfo,PHOENIX,Funk.net";
      MOVIE_TOPICS = "^(Filme|Filme in der ARD|Filme im Ersten|FilmMittwoch im Ersten|SommerKino im Ersten|Spielfilme?|Spielfilm-Highlights|Fernsehfilme?|Kinofilme?|Das kleine Fernsehspiel|ZDF-Fernsehfilm der Woche|Kulturdoku|Dokumentarfilme?|Dokus?)$";
      CACHE_TTL_MINUTES = "30";
      MAX_CONCURRENT_REQUESTS = "8";
    };
    environmentFiles = [config.age.secrets.mediathek-env.path];
  };

  systemd.services = {
    podman-mediathek.restartTriggers = [
      ../../secrets/mediathek-env.age
    ];
    nginx.reloadTriggers = [
      ../../secrets/mediathek-nginx.age
    ];
  };

  services.nginx = {
    appendHttpConfig = ''
      limit_req_zone $binary_remote_addr zone=mediathek_api:10m rate=30r/s;
    '';

    virtualHosts.${domain} = {
      enableACME = true;
      forceSSL = true;
      # Secret path prefix location block is decrypted by agenix so only Stremio
      # clients with the manifest URL can query MediathekViewWeb through nixner.
      # Glob suffix allows build-time `nginx -t` to pass before agenix decrypts.
      extraConfig = ''
        include /run/nginx-mediathek/*.conf;
      '';
      locations = {
        "/" = {
          return = "404";
        };
        "= /health" = {
          proxyPass = "http://127.0.0.1:${toString port}/health";
        };
      };
    };
  };
}
