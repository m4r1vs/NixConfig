{
  configured.server.services.bun-sites = {
    enable = true;
    sites = {
      ccc-stremio = {
        domain = "ccc-stremio.niveri.dev";
        binary = "ccc-stremio";
        sshDeployKeys = [
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFRcbw9Kn71VUV1NBN77ewz9pdE8z6UeOxj7S5YMkHzi deploy-ccc-stremio@github-actions"
        ];
      };
      homepage = {
        domain = "marius.niveri.dev";
        redirectDomains = [
          "niveri.dev"
          "niveri.de"
          "marius.niveri.de"
        ];
        binary = "homepage-server";
        sshDeployKeys = [
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJoptyyY0Gh2QFRVlLc+HcUbock3B9PPY9huPi0H/+IX deploy-homepage@gitlab-ci"
        ];
      };
      josis-art = {
        domain = "josis.art";
        redirectDomains = [
          "www.josis.art"
        ];
        binary = "josis-art";
        sshDeployKeys = [
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJ8hD2rMm3A50zX9vDwOc8xkxhke5Vq8fS0+jMHKmTzH deploy-josis-art@gitlab-ci"
        ];
      };
      terratracker = {
        domain = "terratracker.niveri.dev";
        binary = "terratracker-server";
        user = "terratracker";
        after = ["postgresql.service"];
        requires = ["postgresql.service"];
        environment = {
          DATABASE_URL = "postgresql://terratracker@/terratracker?host=/run/postgresql";
          RP_ID = "terratracker.niveri.dev";
          RP_ORIGIN = "https://terratracker.niveri.dev";
        };
        sshDeployKeys = [
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFyoep0X3DroUgq99UhxUJ2fQz4XQeCH3TRUhD/47TdB deploy-terratracker@gitlab-ci"
        ];
      };
      yt-stremio = {
        domain = "yt-stremio.niveri.dev";
        binary = "yt-stremio";
        user = "yt-stremio";
        environment = {
          DATA_DIR = "/var/lib/yt-stremio";
          RSS_POLL_INTERVAL_MINUTES = "20";
          RSS_CONCURRENCY = "8";
          YOUTUBE_SYNC_INTERVAL_HOURS = "6";
        };
        sshDeployKeys = [
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIbswEUPkttm3JcmSXWooFaK+k7PDqstunIiTJBziqZ9 deploy-yt-stremio@github-actions"
        ];
      };
    };
  };
}
