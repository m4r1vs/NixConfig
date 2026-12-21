{
  lib,
  pkgs,
  ...
}: let
  # Public-key-only recipients for client-side `age` encryption (SEC-10: zero
  # private key material ever touches `brainix`).
  # To add an offline recovery `age1...` public key (whose private key lives
  # strictly in 1Password), append it to `backupRecipients` below.
  backupRecipients = [
    # marius (matching secrets/secrets.nix)
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIN6sMTjk1LAXVX9qRKsB3VgsfqCfcJSeosgoYWTgSHW"
  ];

  recipientsFile = pkgs.writeText "brainix-backup-recipients.txt" (
    lib.concatStringsSep "\n" backupRecipients + "\n"
  );

  bucket = "nixner-hc-backups";

  backupScript = pkgs.writeShellApplication {
    name = "hey-computer-backup";
    runtimeInputs = with pkgs; [
      age
      coreutils
      curl
      gnutar
      jq
      sqlite
      zstd
    ];
    text = ''
      set -euo pipefail
      umask 077

      work_dir=$(mktemp -d "''${TMPDIR:-/tmp}/hc-backup.XXXXXX")
      cleanup() {
        rm -rf -- "$work_dir"
      }
      trap cleanup EXIT INT TERM

      stage="$work_dir/stage"
      install -d -m 700 "$stage/state" "$stage/bridge" "$stage/home"

      # 1. Consistent online SQLite backups (WAL-safe via `.backup`).
      if [ -f /var/lib/hey-computer/state/history.db ]; then
        sqlite3 /var/lib/hey-computer/state/history.db \
          ".timeout 15000" \
          ".backup '$stage/state/history.db'"
      fi
      if [ -f /var/lib/hey-computer/bridge/history.db ]; then
        sqlite3 /var/lib/hey-computer/bridge/history.db \
          ".timeout 15000" \
          ".backup '$stage/bridge/history.db'"
      fi

      # 2. Copy durable state (explicitly excluding /var/lib/hey-computer/vault,
      #    /var/lib/hc-sandboxes, and regenerable caches).
      copy_if_exists() {
        local src="$1"
        local dst="$2"
        if [ -e "$src" ]; then
          install -d -m 700 "$(dirname "$dst")"
          cp -a -- "$src" "$dst"
        fi
      }

      copy_if_exists /var/lib/hey-computer/state/pki "$stage/state/pki"
      copy_if_exists /var/lib/hey-computer/state/vapid "$stage/state/vapid"
      copy_if_exists /var/lib/hey-computer/state/memory.md "$stage/state/memory.md"
      copy_if_exists /var/lib/hey-computer/state/projects "$stage/state/projects"
      copy_if_exists /var/lib/hey-computer/state/proactive "$stage/state/proactive"
      copy_if_exists /var/lib/hey-computer/state/google-workspace-mcp/credentials "$stage/state/google-workspace-mcp/credentials"
      copy_if_exists /var/lib/hey-computer/state/claude-oauth-token "$stage/state/claude-oauth-token"
      copy_if_exists /var/lib/hey-computer/state/mcp_oauth_tokens.json "$stage/state/mcp_oauth_tokens.json"

      # Copy live bridge directory while tolerating GNU tar exit status 1
      # ("file changed as we read it") and still failing on fatal codes (>= 2).
      copy_live_tree() {
        local src="$1"
        local dst="$2"
        local tmp_tar="$work_dir/live-copy.tar"
        local tar_rc=0
        install -d -m 700 "$dst"
        tar -C "$src" \
          --exclude='*.lock' --exclude='.pairing.lock' --exclude='*.sock' \
          -cf "$tmp_tar" . || tar_rc=$?
        if [ "$tar_rc" -gt 1 ]; then
          exit "$tar_rc"
        fi
        tar -C "$dst" -xf "$tmp_tar"
        rm -f -- "$tmp_tar"
      }

      # Bridge linked-device auth (exclude transient pairing locks/sockets).
      if [ -d /var/lib/hey-computer/bridge/whatsapp ]; then
        copy_live_tree /var/lib/hey-computer/bridge/whatsapp "$stage/bridge/whatsapp"
      fi
      if [ -d /var/lib/hey-computer/bridge/signal ]; then
        copy_live_tree /var/lib/hey-computer/bridge/signal "$stage/bridge/signal"
      fi

      # User-home durable config files (rmapi & Newsboat subscriptions).
      copy_if_exists /var/lib/hey-computer/.rmapi "$stage/home/.rmapi"
      copy_if_exists /var/lib/hey-computer/.config/rmapi "$stage/home/.config/rmapi"
      copy_if_exists /var/lib/hey-computer/.config/newsboat/urls "$stage/home/.config/newsboat/urls"

      # 3. Compress & encrypt with public-key `age` only.
      ts=$(date -u +%Y%m%dT%H%M%SZ)
      object_name="brainix/hc-backup-''${ts}.tar.zst.age"
      archive="$work_dir/hc-backup-''${ts}.tar.zst.age"

      tar -C "$stage" -cf - . \
        | zstd -T0 -10 -q \
        | age -R ${recipientsFile} -o "$archive"

      size_bytes=$(stat -c '%s' "$archive")

      # 4. Upload to GCS using the VM's GCE metadata OAuth token (never logged
      #    or passed on argv — SEC-10).
      token=$(curl -fsS --max-time 10 -H "Metadata-Flavor: Google" \
        "http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token" \
        | jq -r '.access_token')
      if [ -z "$token" ] || [ "$token" = "null" ]; then
        echo "Failed to acquire GCE metadata OAuth token for GCS backup upload" >&2
        exit 1
      fi

      printf 'header = "Authorization: Bearer %s"\n' "$token" \
        | curl -fsS --max-time 300 --retry 3 --retry-delay 5 \
          -X POST \
          -K - \
          -H "Content-Type: application/octet-stream" \
          --data-binary "@$archive" \
          "https://storage.googleapis.com/upload/storage/v1/b/${bucket}/o?uploadType=media&name=''${object_name}" \
          >/dev/null

      echo "Uploaded encrypted backup gs://${bucket}/''${object_name} (''${size_bytes} bytes)"
    '';
  };
in {
  systemd.services.hey-computer-backup = {
    description = "Nightly age-encrypted hey-computer state backup to GCS";
    after = ["network-online.target"];
    wants = ["network-online.target"];
    onFailure = ["gcp-alert-unit-failed@%n.service"];
    serviceConfig = {
      Type = "oneshot";
      User = "hey-computer";
      Group = "hey-computer";
      UMask = "0077";
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectSystem = "strict";
      # SQLite WAL `.backup` may touch `-shm` in state/bridge dirs; all archive
      # staging occurs strictly inside PrivateTmp.
      ReadWritePaths = [
        "/var/lib/hey-computer/state"
        "/var/lib/hey-computer/bridge"
      ];
      ReadOnlyPaths = [
        "/var/lib/hey-computer"
      ];
      ExecStart = lib.getExe backupScript;
    };
  };

  systemd.timers.hey-computer-backup = {
    description = "Nightly 03:30 encrypted hey-computer state backup to GCS";
    wantedBy = ["timers.target"];
    timerConfig = {
      OnCalendar = "*-*-* 03:30:00";
      Persistent = true;
      RandomizedDelaySec = "5m";
    };
  };
}
