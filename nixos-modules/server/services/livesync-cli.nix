{
  lib,
  config,
  pkgs,
  ...
}:
with lib; let
  cfg = config.configured.server.services.livesync-cli;
  settingsFile = "${cfg.stateDir}/settings.json";
  databaseDir = "${cfg.stateDir}/db";

  # The CLI with the paths of the service, for setup and maintenance. Only one
  # process may use the database, so stop the service first.
  vaultCommand = pkgs.writeShellScriptBin "livesync-vault" ''
    if ${pkgs.systemd}/bin/systemctl is-active --quiet livesync-cli.service; then
      echo "Stop livesync-cli.service first: only one process may use its database" >&2
      exit 1
    fi
    umask 077
    exec ${getExe cfg.package} ${escapeShellArg databaseDir} \
      --settings ${escapeShellArg settingsFile} --vault ${escapeShellArg cfg.vaultDir} "$@"
  '';

  /*
  The daemon exits when the server is unreachable while it starts, so wait for
  the server first. Otherwise an outage during a boot would use up the restart
  limit. This is not an ExecStartPre, since that would block deployments.
  */
  start = pkgs.writeShellScript "livesync-cli-start" ''
    failures=0
    # CouchDB answers 401 without a login, nginx 502 while CouchDB is down
    until status=$(${getExe pkgs.curl} -s -o /dev/null -m 20 -w '%{http_code}' ${escapeShellArg "${cfg.serverUrl}/"}) \
      && [ "$status" -lt 500 ]; do
      failures=$((failures + 1))
      echo "Server not reachable ($failures consecutive): HTTP $status"
      sleep 30
    done
    exec "$@"
  '';
in {
  options.configured.server.services.livesync-cli = {
    enable = mkEnableOption "continuous two-way sync of an Obsidian vault through Self-hosted LiveSync";
    package = mkPackageOption pkgs "livesync-cli" {};
    user = mkOption {
      type = types.str;
      description = "User owning the vault.";
    };
    group = mkOption {
      type = types.str;
      description = "Group owning the vault.";
    };
    vaultDir = mkOption {
      type = types.str;
      description = "Directory of the vault.";
    };
    stateDir = mkOption {
      type = types.str;
      description = "Private directory with the settings (which hold credentials) and the local database, outside the vault.";
    };
    markerFile = mkOption {
      type = types.str;
      default = "${cfg.stateDir}/bootstrapped";
      readOnly = true;
      description = "The service only starts once this file exists, which is created by hand after the first fetch.";
    };
    serverUrl = mkOption {
      type = types.str;
      example = "https://livesync.example.com";
      description = "Address of the CouchDB, to wait for it before starting. The CLI itself reads it from its settings.";
    };
    interval = mkOption {
      type = types.ints.positive;
      default = 10;
      description = ''
        Seconds between two syncs. Polling, because the continuous mode can stop
        without a notice (https://github.com/vrtmrz/obsidian-livesync/issues/1401).
      '';
    };
    inaccessiblePaths = mkOption {
      type = types.listOf types.str;
      default = [];
      description = "Paths hidden from the service.";
    };
    onFailureUnits = mkOption {
      type = types.listOf types.str;
      default = [];
      description = "Units started when the service fails.";
    };
  };

  config = mkIf cfg.enable {
    environment.systemPackages = [vaultCommand];

    systemd = {
      tmpfiles.rules = [
        "d ${cfg.vaultDir} 0700 ${cfg.user} ${cfg.group} -"
        "d ${cfg.stateDir} 0700 ${cfg.user} ${cfg.group} -"
        "d ${databaseDir} 0700 ${cfg.user} ${cfg.group} -"
      ];

      services.livesync-cli = {
        description = "Obsidian vault sync (Self-hosted LiveSync)";
        after = ["network-online.target"];
        wants = ["network-online.target"];
        wantedBy = ["multi-user.target"];
        onFailure = cfg.onFailureUnits;
        unitConfig.ConditionPathExists = cfg.markerFile;
        /*
        The daemon refuses to start when many files are missing, because it
        would record them as deleted on every device. Retrying forever could
        slip past that limit while files come back, so give up and alert. For
        the same reason never add --ignore-offline-deletion-limit here.
        */
        startLimitIntervalSec = 3600;
        startLimitBurst = 5;
        serviceConfig = {
          User = cfg.user;
          Group = cfg.group;
          WorkingDirectory = cfg.stateDir;
          ExecStart = escapeShellArgs [
            start
            (getExe cfg.package)
            databaseDir
            "--settings"
            settingsFile
            "--vault"
            cfg.vaultDir
            "--interval"
            (toString cfg.interval)
            "daemon"
          ];
          Restart = "on-failure";
          RestartSec = 60;
          UMask = "0077";
          NoNewPrivileges = true;
          PrivateTmp = true;
          ProtectSystem = "strict";
          ProtectHome = "tmpfs";
          InaccessiblePaths = cfg.inaccessiblePaths;
          ReadWritePaths = [cfg.vaultDir cfg.stateDir];
        };
      };
    };
  };
}
