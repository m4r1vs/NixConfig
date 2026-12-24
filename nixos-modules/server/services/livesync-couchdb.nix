{
  lib,
  config,
  pkgs,
  ...
}:
with lib; let
  cfg = config.configured.server.services.livesync-couchdb;
  couch = config.services.couchdb;
  upstream = "http://${couch.bindAddress}:${toString couch.port}";

  /*
  Creates the account the devices use and their database. The account is admin
  of that one database, not of the server, so a device can neither change the
  server's configuration nor drop the database.
  */
  provision = pkgs.writeShellApplication {
    name = "livesync-couchdb-provision";
    runtimeInputs = with pkgs; [coreutils curl gnused jq];
    text = ''
      umask 077
      work=$(mktemp -d)
      trap 'rm -rf -- "$work"' EXIT

      admin_password=$(sed -n 's/^${couch.adminUser} *= *//p' ${escapeShellArg cfg.adminConfigFile})
      device_password=$(cat ${escapeShellArg cfg.passwordFile})
      if [ -z "$admin_password" ] || [ -z "$device_password" ]; then
        echo "The admin or device password is empty" >&2
        exit 1
      fi

      # Passwords go through files, never through argv
      printf 'user = "%s:%s"\n' ${escapeShellArg couch.adminUser} "$admin_password" >"$work/admin"
      printf 'user = "%s:%s"\n' ${escapeShellArg cfg.user} "$device_password" >"$work/device"
      printf '%s' "$device_password" >"$work/password"

      # status <credentials> <path> [curl arguments…]: print the HTTP status
      status() {
        local credentials="$1" path="$2"
        shift 2
        curl -sS --max-time 30 -K "$work/$credentials" -o "$work/body" -w '%{http_code}' \
          -H 'Content-Type: application/json' "$@" "${upstream}$path"
      }
      # expect <what> <status> <accepted…>
      expect() {
        local what="$1" got="$2" want
        shift 2
        for want in "$@"; do
          [ "$got" = "$want" ] && return 0
        done
        echo "$what failed with HTTP $got: $(cat "$work/body")" >&2
        exit 1
      }

      # _users appears shortly after the first start of a single node
      ready=
      for _ in $(seq 60); do
        if [ "$(status admin /_users 2>/dev/null || true)" = 200 ]; then
          ready=1
          break
        fi
        sleep 1
      done
      if [ -z "$ready" ]; then
        echo "CouchDB did not become ready" >&2
        exit 1
      fi

      if [ "$(status device /_session)" != 200 ]; then
        doc="/_users/org.couchdb.user:${cfg.user}"
        got=$(status admin "$doc")
        expect "Reading the device account" "$got" 200 404
        rev='{}'
        [ "$got" = 200 ] && rev=$(jq -c '{_rev}' "$work/body")
        jq -n --argjson rev "$rev" --arg name ${escapeShellArg cfg.user} --rawfile password "$work/password" \
          '{name: $name, password: $password, roles: [], type: "user"} + $rev' >"$work/user.json"
        expect "Writing the device account" "$(status admin "$doc" -X PUT --data-binary "@$work/user.json")" 201
      fi

      expect "Creating the database" "$(status admin /${cfg.database} -X PUT)" 201 412

      jq -n --arg name ${escapeShellArg cfg.user} \
        '{admins: {names: [$name], roles: []}, members: {names: [$name], roles: []}}' >"$work/security.json"
      expect "Restricting the database" \
        "$(status admin /${cfg.database}/_security -X PUT --data-binary "@$work/security.json")" 200

      expect "Opening the database as the devices do" "$(status device /${cfg.database})" 200
    '';
  };
in {
  options.configured.server.services.livesync-couchdb = {
    enable = mkEnableOption "CouchDB behind nginx for Self-hosted LiveSync (Obsidian vault sync)";
    domain = mkOption {
      type = types.singleLineStr;
      example = "livesync.example.com";
      description = "Domain the devices sync with. Only the vault's database is reachable there.";
    };
    database = mkOption {
      type = types.strMatching "[a-z][a-z0-9_-]*";
      default = "obsidian";
      description = "Name of the vault's database.";
    };
    user = mkOption {
      type = types.strMatching "[a-z][a-z0-9_-]*";
      default = "obsidian";
      description = "CouchDB account of the devices, admin of the vault's database only.";
    };
    uuid = mkOption {
      type = types.strMatching "[0-9a-f]{32}";
      description = ''
        Identity of the server. The clients tie their sync checkpoints to it, so
        changing it makes every device compare the whole vault again.
      '';
    };
    adminConfigFile = mkOption {
      type = types.str;
      description = ''
        File with an INI fragment readable by CouchDB: the server admin
        (`[admins]`) and the cookie secret (`[chttpd_auth] secret`).
      '';
    };
    passwordFile = mkOption {
      type = types.str;
      description = "File with the password of the devices' account.";
    };
  };

  config = mkIf cfg.enable {
    services = {
      couchdb = {
        enable = true;
        bindAddress = "127.0.0.1";
        extraConfigFiles = [cfg.adminConfigFile];
        /*
        CouchDB writes the hashed admin password and other runtime changes to
        this last file, where they would override the settings here for good.
        So it starts empty every time.
        */
        configFile = "/run/couchdb/local.ini";
        # What LiveSync's utils/couchdb/provision.ts sets at runtime
        extraConfig = {
          couchdb = {
            inherit (cfg) uuid;
            single_node = true;
            max_document_size = 50000000;
          };
          chttpd = {
            require_valid_user = true;
            enable_cors = true;
            max_http_request_size = 4294967296;
          };
          chttpd_auth.require_valid_user = true;
          httpd = {
            enable_cors = true;
            WWW-Authenticate = ''Basic realm="couchdb"'';
          };
          cors = {
            credentials = true;
            # Obsidian on desktop, iOS and Android
            origins = "app://obsidian.md,capacitor://localhost,http://localhost";
            headers = "accept, authorization, content-type, origin, referer";
            methods = "GET, PUT, POST, HEAD, DELETE";
            max_age = 3600;
          };
          log = {
            writer = "stderr";
            # "notice" logs every request, which nginx does already
            level = "warning";
          };
        };
      };

      nginx.virtualHosts.${cfg.domain} = let
        # No URI after the port: nginx has to pass the encoded path unchanged
        location = {
          proxyPass = upstream;
          extraConfig = ''
            proxy_buffering off;
            proxy_request_buffering off;
            proxy_read_timeout 10m;
          '';
        };
      in {
        forceSSL = true;
        enableACME = true;
        # The content is encrypted, and compressing would hold back change feeds
        extraConfig = ''
          client_max_body_size 128m;
          gzip off;
          brotli off;
        '';
        locations = {
          # Clients read the server's uuid here
          "= /" = location;
          "= /_session" = location;
          "= /${cfg.database}" = location;
          "/${cfg.database}/" = location;
          # The admin interface, the configuration and the accounts stay local
          "/".return = "404";
        };
      };
    };

    systemd.services = {
      couchdb = {
        preStart = mkBefore "rm -f ${couch.configFile}";
        # Erlang's port mapper would listen on every interface
        environment.ERL_EPMD_ADDRESS = "127.0.0.1";
        serviceConfig = {
          Restart = "on-failure";
          RestartSec = 5;
          UMask = "0077";
          NoNewPrivileges = true;
          PrivateTmp = true;
          ProtectHome = true;
          ProtectSystem = "strict";
          ReadWritePaths = [couch.databaseDir "/run/couchdb"];
        };
      };

      livesync-couchdb-provision = {
        description = "Create the LiveSync database and the devices' account";
        after = ["couchdb.service"];
        requires = ["couchdb.service"];
        wantedBy = ["multi-user.target"];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          User = couch.user;
          Group = couch.group;
          ExecStart = getExe provision;
          NoNewPrivileges = true;
          PrivateTmp = true;
          ProtectHome = true;
          ProtectSystem = "strict";
        };
      };
    };
  };
}
