{
  configured.server.services.bun-sites = {
    enable = true;
    sites = {
      homepage = {
        domain = "marius.niveri.dev";
        redirectDomains = [
          "niveri.dev"
          "niveri.de"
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
    };
  };
}
