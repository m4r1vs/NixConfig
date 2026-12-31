# Watchlist add-on for Stremio (https://watchlist.niveri.dev, github:m4r1vs/stremio-watchlist).
# Its database is in postgres.nix.
{
  config,
  lib,
  ...
}: let
  # The key of the Stremio account. Without it the watchlist works, but is not synced with the Library.
  hasAuthKey = builtins.pathExists ../../secrets/stremio-auth-key.age;
  secret = file: {
    inherit file;
    owner = "root";
    mode = "0400";
  };
in {
  age.secrets =
    {
      stremio-watchlist-env = secret ../../secrets/stremio-watchlist-env.age;
    }
    // lib.optionalAttrs hasAuthKey {
      stremio-auth-key = secret ../../secrets/stremio-auth-key.age;
    };

  configured.server.services.bun-sites.sites.stremio-watchlist = {
    domain = "watchlist.niveri.dev";
    user = "watchlist";
    after = ["postgresql.service"];
    requires = ["postgresql.service"];
    environment = {
      DATABASE_URL = "postgresql://watchlist@/watchlist?host=/run/postgresql";
      # Remove it to stop every change of the Library. `stremio-ctl sync` then tells what would change.
      LIBRARY_WRITE = "1";
    };
    environmentFiles =
      [config.age.secrets.stremio-watchlist-env.path]
      ++ lib.optional hasAuthKey config.age.secrets.stremio-auth-key.path;
    sshDeployKeys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILRVjZRbiQZC0YqlGzpikEkVP5SjYt5UJxqRv3oVWzZu deploy-stremio-watchlist@github-actions"
    ];
  };

  # agenix keeps the path when a secret changes, so restart on content updates.
  systemd.services.site-stremio-watchlist.restartTriggers =
    [../../secrets/stremio-watchlist-env.age]
    ++ lib.optional hasAuthKey ../../secrets/stremio-auth-key.age;
}
