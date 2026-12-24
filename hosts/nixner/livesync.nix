{config, ...}: let
  secret = file: {
    inherit file;
    owner = config.services.couchdb.user;
    inherit (config.services.couchdb) group;
    mode = "0400";
  };
in {
  age.secrets = {
    couchdb-admin = secret ../../secrets/couchdb-admin.age;
    couchdb-livesync-password = secret ../../secrets/couchdb-livesync-password.age;
  };

  # Obsidian vault sync, see nixos-modules/server/docs/LIVESYNC.md
  configured.server.services.livesync-couchdb = {
    enable = true;
    domain = "livesync.niveri.dev";
    uuid = "3f92806ae628ac530f835cf62ae179ea";
    adminConfigFile = config.age.secrets.couchdb-admin.path;
    passwordFile = config.age.secrets.couchdb-livesync-password.path;
  };

  # agenix keeps the path when a secret changes, so restart on the content
  systemd.services = {
    couchdb.restartTriggers = [../../secrets/couchdb-admin.age];
    livesync-couchdb-provision.restartTriggers = [
      ../../secrets/couchdb-admin.age
      ../../secrets/couchdb-livesync-password.age
    ];
  };
}
