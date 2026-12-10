{
  lib,
  pkgs,
  ...
}: let
  gcsBucket = "nixner-postgres-backups";

  uploadToGcs = pkgs.writeShellScript "postgresql-backup-upload-gcs" ''
    set -euo pipefail
    backup_file="/var/backup/postgresql/terratracker.sql.zstd"
    object_name="terratracker/terratracker-$(${pkgs.coreutils}/bin/date -u +%Y-%m-%dT%H%M%SZ).sql.zstd"
    token=$(${pkgs.curl}/bin/curl -fsS -H "Metadata-Flavor: Google" \
      "http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token" \
      | ${pkgs.jq}/bin/jq -r .access_token)
    ${pkgs.curl}/bin/curl -fsS -X POST \
      -H "Authorization: Bearer $token" \
      -H "Content-Type: application/zstd" \
      --data-binary "@$backup_file" \
      "https://storage.googleapis.com/upload/storage/v1/b/${gcsBucket}/o?uploadType=media&name=$object_name" \
      >/dev/null
  '';
in {
  users.groups.terratracker = {};
  users.users.terratracker = {
    isSystemUser = true;
    group = "terratracker";
  };

  services.postgresql = {
    enable = true;
    # Pinned explicitly so nixpkgs bumps never trigger an unexpected major upgrade.
    package = pkgs.postgresql_18;
    enableTCPIP = false;
    ensureDatabases = ["terratracker"];
    ensureUsers = [
      {
        name = "terratracker";
        ensureDBOwnership = true;
      }
    ];
    settings = {
      # NixOS's enableTCPIP = false defaults listen_addresses to "localhost"; force "" for Unix-socket-only.
      listen_addresses = lib.mkForce "";
      shared_buffers = "256MB";
      work_mem = "8MB";
      maintenance_work_mem = "64MB";
      effective_cache_size = "1GB";
      log_connections = true;
      log_disconnections = true;
      log_min_duration_statement = 200;
      log_statement = "ddl";
      log_lock_waits = true;
      log_checkpoints = true;
    };
  };

  services.postgresqlBackup = {
    enable = true;
    databases = ["terratracker"];
    startAt = "*-*-* 03:30:00";
    compression = "zstd";
  };

  systemd.services.postgresqlBackup-terratracker.serviceConfig.ExecStartPost = [
    uploadToGcs
  ];
}
