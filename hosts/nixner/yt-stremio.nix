# Self-hosted YouTube Subscriptions RSS Stremio addon (https://yt-stremio.niveri.dev)
# Push-deployed from m4r1vs/yt-rss-stremio-addon via bun-sites (./sites.nix).
# Protected behind a secret path prefix in Nginx (so Stremio clients work anywhere
# without VPN while / returns 404), plus ADMIN_TOKEN bearer auth on /admin/*.
{
  config,
  lib,
  ...
}: let
  domain = "yt-stremio.niveri.dev";
in {
  users.groups.yt-stremio = {};
  users.users.yt-stremio = {
    isSystemUser = true;
    group = "yt-stremio";
  };

  age.secrets = {
    yt-stremio-env = {
      file = ../../secrets/yt-stremio-env.age;
      owner = "yt-stremio";
      group = "yt-stremio";
      mode = "0400";
    };
    yt-stremio-nginx = {
      file = ../../secrets/yt-stremio-nginx.age;
      path = "/run/nginx-yt-stremio/location.conf";
      owner = config.services.nginx.user;
      inherit (config.services.nginx) group;
      mode = "0400";
    };
  };

  systemd.tmpfiles.rules = [
    "d /run/nginx-yt-stremio 0750 ${config.services.nginx.user} ${config.services.nginx.group} -"
  ];

  systemd.services = {
    site-yt-stremio = {
      restartTriggers = [../../secrets/yt-stremio-env.age];
      serviceConfig = {
        StateDirectory = "yt-stremio";
        StateDirectoryMode = "0750";
        EnvironmentFile = config.age.secrets.yt-stremio-env.path;
      };
    };
    nginx.reloadTriggers = [../../secrets/yt-stremio-nginx.age];
  };

  services.nginx = {
    appendHttpConfig = ''
      limit_req_zone $binary_remote_addr zone=yt_stremio_api:10m rate=30r/s;
    '';

    virtualHosts.${domain} = {
      extraConfig = ''
        include /run/nginx-yt-stremio/*.conf;
      '';
      locations = {
        "/" = lib.mkForce {
          return = "404";
        };
        "= /health" = {
          proxyPass = "http://unix:/run/site-yt-stremio/server.sock:/health";
        };
      };
    };
  };
}
