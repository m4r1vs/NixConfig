{
  config,
  host,
  lib,
  osConfig,
  pkgs,
  ...
}:
with lib; let
  cfg = config.services.configured.rclone-gdrive;
  ageSecrets = osConfig.age.secrets or {};
  helpers = import ../scriptLib.nix {
    inherit pkgs;
    config = osConfig;
  };

  remoteUpper = toUpper cfg.remoteName;
  clientIdEnvVar = "RCLONE_CONFIG_${remoteUpper}_CLIENT_ID";
  clientSecretEnvVar = "RCLONE_CONFIG_${remoteUpper}_CLIENT_SECRET";
  remoteSpec = "${cfg.remoteName}:${cfg.remotePath}";
  rcloneBin = "${cfg.package}/bin/rclone";

  mountExtraArgs =
    optional cfg.allowOther "--allow-other"
    ++ cfg.extraArgs;

  # Load Google OAuth client_id & client_secret from the agenix JSON file into
  # remote-scoped rclone env vars (RCLONE_CONFIG_<REMOTE>_CLIENT_ID/_SECRET).
  # Precedence in rclone: CLI flags > RCLONE_CONFIG_<REMOTE>_* > RCLONE_DRIVE_*
  # > rclone.conf, so this overrides defaults for this remote only without
  # copying client secrets into ~/.config/rclone/rclone.conf or process argv.
  loadClientSecretStrict = optionalString (cfg.clientSecretFile != null) ''
    secret_file=${escapeShellArg cfg.clientSecretFile}
    if [ ! -r "$secret_file" ]; then
      echo "rclone-gdrive: OAuth client secret file '$secret_file' is missing or unreadable." >&2
      exit 1
    fi

    client_id=$(jq -r '(.installed // .web).client_id // empty' "$secret_file")
    client_secret=$(jq -r '(.installed // .web).client_secret // empty' "$secret_file")
    if [ -z "$client_id" ] || [ -z "$client_secret" ]; then
      echo "rclone-gdrive: failed to read client_id/client_secret from '$secret_file'." >&2
      exit 1
    fi

    export ${clientIdEnvVar}="$client_id"
    export ${clientSecretEnvVar}="$client_secret"
  '';

  # Wrapper for `rclone-gdrive.service`: injects OAuth client credentials from
  # agenix, puts /run/wrappers/bin first on PATH so rclone finds NixOS's setuid
  # fusermount3 wrapper, and execs `rclone mount` directly so MainPID is
  # preserved for systemd Type=notify.
  rcloneGdriveMount = helpers.mkScript {
    name = "rclone-gdrive-mount";
    runtimeInputs =
      [
        pkgs.coreutils
        pkgs.gnugrep
      ]
      ++ optional (cfg.clientSecretFile != null) pkgs.jq;
    text = ''
      config_file=${escapeShellArg cfg.configFile}
      remote_name=${escapeShellArg cfg.remoteName}
      remote_spec=${escapeShellArg remoteSpec}
      mount_point=${escapeShellArg cfg.mountPoint}
      cache_dir=${escapeShellArg cfg.cacheDir}

      export PATH="/run/wrappers/bin:$PATH"

      if [ ! -r "$config_file" ]; then
        echo "rclone-gdrive: config file '$config_file' not found; run 'gdrive-auth' first." >&2
        exit 1
      fi

      if ! ${rcloneBin} --config="$config_file" listremotes | grep -Fxq "''${remote_name}:"; then
        echo "rclone-gdrive: remote '$remote_name:' is not configured in '$config_file'; run 'gdrive-auth' first." >&2
        exit 1
      fi

      ${loadClientSecretStrict}

      exec ${rcloneBin} mount \
        "$remote_spec" \
        "$mount_point" \
        --config="$config_file" \
        --cache-dir="$cache_dir" \
        --vfs-cache-mode=full \
        --vfs-cache-max-size=${escapeShellArg cfg.vfsCacheMaxSize} \
        --vfs-cache-max-age=${escapeShellArg cfg.vfsCacheMaxAge} \
        --vfs-read-ahead=${escapeShellArg cfg.vfsReadAhead} \
        --dir-cache-time=${escapeShellArg cfg.dirCacheTime} \
        --attr-timeout=${escapeShellArg cfg.attrTimeout}${optionalString (mountExtraArgs != []) (" \\\n        " + concatMapStringsSep " \\\n        " escapeShellArg mountExtraArgs)}
    '';
  };

  # Interactive CLI wrapper for `rclone`: keeps /run/wrappers/bin ahead of
  # nixpkgs's unprivileged fuse3 and injects remote-scoped OAuth credentials
  # when the agenix secret is present so `rclone lsd gdrive:` can refresh
  # expired tokens seamlessly without storing client_id/secret in rclone.conf.
  rcloneWrapperScript = helpers.mkScript {
    name = "rclone";
    runtimeInputs = optional (cfg.clientSecretFile != null) pkgs.jq;
    text = ''
      export PATH="/run/wrappers/bin:$PATH"
      ${optionalString (cfg.clientSecretFile != null) ''
        secret_file=${escapeShellArg cfg.clientSecretFile}
        if [ -r "$secret_file" ] \
          && [ -z "''${${clientIdEnvVar}:-}" ] \
          && [ -z "''${${clientSecretEnvVar}:-}" ]; then
          client_id=$(jq -r '(.installed // .web).client_id // empty' "$secret_file" 2>/dev/null || true)
          client_secret=$(jq -r '(.installed // .web).client_secret // empty' "$secret_file" 2>/dev/null || true)
          if [ -n "$client_id" ] && [ -n "$client_secret" ]; then
            export ${clientIdEnvVar}="$client_id"
            export ${clientSecretEnvVar}="$client_secret"
          fi
        fi
      ''}
      exec ${rcloneBin} "$@"
    '';
  };

  rcloneWrapped = pkgs.symlinkJoin {
    name = "rclone-gdrive-wrapped-${cfg.package.version}";
    paths = [cfg.package];
    postBuild = ''
      rm -f "$out/bin/rclone"
      ln -s ${rcloneWrapperScript} "$out/bin/rclone"
    '';
    meta.mainProgram = "rclone";
  };

  # One-time setup & re-auth helper: configures/re-authenticates the mutable
  # rclone.conf using the agenix OAuth Desktop client credentials, enforces
  # 0600 permissions, and restarts rclone-gdrive.service.
  gdriveAuthScript = helpers.mkScript {
    name = "gdrive-auth";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.jq
      pkgs.systemd
    ];
    text = ''
      config_file=${escapeShellArg cfg.configFile}
      remote_name=${escapeShellArg cfg.remoteName}
      mount_point=${escapeShellArg cfg.mountPoint}
      scope=${escapeShellArg cfg.scope}

      usage() {
        cat <<'EOF'
      Usage: gdrive-auth [options]
        Authorize (or re-authorize) the rclone Google Drive remote using the
        host's agenix Google OAuth client secret and start rclone-gdrive.service.

      Options:
        --no-start      Only update rclone.conf; do not restart rclone-gdrive.service
        --shared-drive  Prompt to select a Shared Drive (Team Drive)
        --remote-auth   Use headless/remote OAuth flow (config_is_local=false)
        -h, --help      Show this help message
      EOF
      }

      start_service=true
      skip_team_drive=true
      is_local=true

      while [ "$#" -gt 0 ]; do
        case "$1" in
          --no-start)
            start_service=false
            shift
            ;;
          --shared-drive)
            skip_team_drive=false
            shift
            ;;
          --remote-auth)
            is_local=false
            shift
            ;;
          -h|--help)
            usage
            exit 0
            ;;
          *)
            echo "gdrive-auth: unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
        esac
      done

      if [ -L "$config_file" ]; then
        target=$(readlink -f -- "$config_file" 2>/dev/null || true)
        case "$target" in
          /nix/store/*)
            echo "gdrive-auth: '$config_file' points into /nix/store ($target)." >&2
            echo "rclone.conf must be mutable so rclone can persist hourly OAuth token refreshes." >&2
            exit 1
            ;;
        esac
      fi

      ${loadClientSecretStrict}

      install -d -m 700 "$(dirname -- "$config_file")"

      cfg_args=(
        "scope=$scope"
        "config_is_local=$is_local"
      )
      if [ "$skip_team_drive" = true ]; then
        cfg_args+=("config_change_team_drive=false")
      fi

      if [ -f "$config_file" ] \
        && ${rcloneBin} --config="$config_file" listremotes | grep -Fxq "''${remote_name}:"; then
        echo "Re-authorizing existing remote '$remote_name:' in '$config_file'..."
        ${rcloneBin} --config="$config_file" config update "$remote_name" \
          "config_refresh_token=true" \
          "''${cfg_args[@]}"
      else
        echo "Configuring and authorizing new remote '$remote_name:' in '$config_file'..."
        ${rcloneBin} --config="$config_file" config create "$remote_name" drive \
          "''${cfg_args[@]}"
      fi

      chmod 600 "$config_file"

      if ! ${rcloneBin} --config="$config_file" config dump \
        | jq -e --arg r "$remote_name" '.[$r].token? | type == "string" and length > 0' >/dev/null; then
        echo "gdrive-auth: authorization did not write an OAuth token for '$remote_name:'." >&2
        exit 1
      fi

      echo "Authorized '$remote_name:' in '$config_file' (mode 0600)."

      if [ "$start_service" = true ]; then
        if systemctl --user cat rclone-gdrive.service >/dev/null 2>&1; then
          echo "Starting rclone-gdrive.service..."
          systemctl --user restart rclone-gdrive.service
          echo "Google Drive streaming mount is active at '$mount_point'."
        else
          echo "rclone-gdrive.service is not loaded yet. After rebuilding/relogging, run:"
          echo "  systemctl --user start rclone-gdrive.service"
        fi
      fi
    '';
  };

  gdriveAuthPkg = pkgs.runCommand "gdrive-auth" {} ''
    mkdir -p "$out/bin"
    ln -s ${gdriveAuthScript} "$out/bin/gdrive-auth"
  '';
in {
  options.services.configured.rclone-gdrive = {
    enable = mkEnableOption "Google Drive VFS streaming mount via rclone";

    package = mkOption {
      type = types.package;
      default = pkgs.rclone;
      defaultText = literalExpression "pkgs.rclone";
      description = "Base rclone package wrapped with OAuth client injection and /run/wrappers/bin PATH ordering.";
    };

    remoteName = mkOption {
      type = types.str;
      default = "gdrive";
      description = ''
        Name of the Google Drive remote in `rclone.conf` (alphanumeric and
        underscores only so `RCLONE_CONFIG_<REMOTE>_*` env vars match rclone's
        lookup rules cleanly).
      '';
    };

    remotePath = mkOption {
      type = types.str;
      default = "";
      description = "Optional subdirectory inside the Google Drive remote to mount (empty mounts the root).";
    };

    mountPoint = mkOption {
      type = types.str;
      default = "${config.home.homeDirectory}/gdrive";
      description = "Local directory where Google Drive is mounted.";
    };

    configFile = mkOption {
      type = types.str;
      default = "${config.xdg.configHome}/rclone/rclone.conf";
      description = ''
        Path to the mutable `rclone.conf`. Intentionally not managed via
        `xdg.configFile` or `programs.rclone.remotes` so hourly OAuth token
        refreshes persist cleanly.
      '';
    };

    cacheDir = mkOption {
      type = types.str;
      default = "${config.xdg.cacheHome}/rclone";
      description = "Sparse VFS chunk cache directory for streamed Google Drive files.";
    };

    scope = mkOption {
      type = types.str;
      default = "drive";
      description = "Google Drive OAuth scope requested by `gdrive-auth` (e.g. `drive`, `drive.readonly`).";
    };

    clientSecretFile = mkOption {
      type = types.nullOr types.str;
      default =
        if ageSecrets ? google-workspace-client-secret
        then ageSecrets.google-workspace-client-secret.path
        else null;
      description = ''
        Path to the Google Cloud OAuth Desktop client JSON file
        (`{"installed": {"client_id": ..., "client_secret": ...}}`), kept
        outside `/nix/store`. When set, `rclone-gdrive.service`, `gdrive-auth`,
        and the wrapped `rclone` CLI inject `RCLONE_CONFIG_<REMOTE>_CLIENT_ID`
        and `RCLONE_CONFIG_<REMOTE>_CLIENT_SECRET` at runtime.
      '';
    };

    vfsCacheMaxSize = mkOption {
      type = types.str;
      default = "20G";
      description = "Maximum on-disk size of the sparse VFS cache (`--vfs-cache-max-size`).";
    };

    vfsCacheMaxAge = mkOption {
      type = types.str;
      default = "72h";
      description = "Maximum age of unused cached chunks before eviction (`--vfs-cache-max-age`).";
    };

    vfsReadAhead = mkOption {
      type = types.str;
      default = "128M";
      description = "Read-ahead window for sequential streaming reads (`--vfs-read-ahead`).";
    };

    dirCacheTime = mkOption {
      type = types.str;
      default = "1000h";
      description = "Directory listing cache lifetime (`--dir-cache-time`; Google Drive pushes change notifications via ChangeNotify).";
    };

    attrTimeout = mkOption {
      type = types.str;
      default = "1000h";
      description = "Kernel FUSE attribute cache lifetime (`--attr-timeout`).";
    };

    allowOther = mkOption {
      type = types.bool;
      default = false;
      description = "Pass `--allow-other` to `rclone mount` (requires NixOS `programs.fuse.userAllowOther = true`).";
    };

    extraArgs = mkOption {
      type = types.listOf types.str;
      default = [];
      description = "Additional command-line flags passed to `rclone mount`.";
    };
  };

  config = mkIf (cfg.enable && host.isLinux) {
    assertions = [
      {
        assertion = builtins.match "^[A-Za-z0-9_]+$" cfg.remoteName != null;
        message = "services.configured.rclone-gdrive.remoteName (${cfg.remoteName}) must match ^[A-Za-z0-9_]+$ for RCLONE_CONFIG_<REMOTE>_* env injection.";
      }
      {
        assertion = !cfg.allowOther || (osConfig.programs.fuse.userAllowOther or false);
        message = "services.configured.rclone-gdrive.allowOther requires NixOS programs.fuse.userAllowOther = true.";
      }
    ];

    home.packages = [
      rcloneWrapped
      gdriveAuthPkg
    ];

    systemd.user.services.rclone-gdrive = {
      Unit = {
        Description = "Google Drive streaming mount (rclone)";
        After = ["network-online.target"];
        Wants = ["network-online.target"];
        ConditionPathExists = cfg.configFile;
      };
      Service = {
        Type = "notify";
        Environment = [
          "PATH=/run/wrappers/bin:/run/current-system/sw/bin"
        ];
        ExecStartPre = [
          "-/run/wrappers/bin/fusermount3 -uz ${builtins.toJSON cfg.mountPoint}"
          "${pkgs.coreutils}/bin/mkdir -p ${builtins.toJSON cfg.mountPoint}"
        ];
        ExecStart = "${rcloneGdriveMount}";
        ExecStop = "-/run/wrappers/bin/fusermount3 -uz ${builtins.toJSON cfg.mountPoint}";
        Restart = "on-failure";
        RestartSec = "10s";
      };
      Install = {
        WantedBy = ["default.target"];
      };
    };
  };
}
