# PostgreSQL & Automated GCS Backups (`nixner`)

Stateful web apps on `nixner` (`TerraTracker` and `stremio-watchlist`) use a local PostgreSQL instance declared in [`hosts/nixner/postgres.nix`](../../../hosts/nixner/postgres.nix), with passwordless Unix-socket peer authentication and daily off-site backups to Google Cloud Storage.

See also:
- [Server & Deployment Architecture (`DEPLOYMENT.md`)](./DEPLOYMENT.md) — host overview and `comin` GitOps
- [Hosting Bun/SvelteKit Apps (`BUN-APPS.md`)](./BUN-APPS.md) — configuring `bun-sites` units

---

## Configuration & Design Choices

| Setting | Value | Rationale |
| :--- | :--- | :--- |
| Package | `pkgs.postgresql_18` | Pinned explicitly so nixpkgs channel bumps never trigger an unexpected major-version upgrade (which breaks existing data directories). |
| Networking | `enableTCPIP = false` + `settings.listen_addresses = lib.mkForce ""` | Listens strictly on `/run/postgresql` (no loopback TCP socket); zero network exposure and no firewall rules needed. |
| Authentication | Local Unix-socket **peer auth** | Each app runs as a dedicated static Linux system user matching its PostgreSQL role name (`ensureDBOwnership = true`). No DB passwords or secret files to manage or rotate. |
| Memory tuning | `shared_buffers = 256MB`, `work_mem = 8MB`, `maintenance_work_mem = 64MB`, `effective_cache_size = 1GB` | Sized conservatively for a 4 GB RAM `e2-medium` VM shared with Nginx, BIND, Bun apps, and `comin`. |
| Diagnostic logging | `log_connections`, `log_disconnections`, `log_min_duration_statement = 200`, `log_statement = "ddl"`, `log_lock_waits`, `log_checkpoints` | Captures connection lifecycle, slow queries (>200ms), schema DDL, lock contention, and checkpoints in journald (30-day retention). |
| Schema migrations | In-app on startup | Apps run their own idempotent migrations at boot (e.g. TerraTracker runs Kysely `migrateToLatest()` in SvelteKit's `ServerInit` hook in `frontend/src/hooks.server.ts`) instead of maintaining a separate migration job. |

### Connecting a `bun-sites` app to PostgreSQL

Because peer authentication matches the calling Linux UID to the PostgreSQL role, a database-backed site **cannot** use `DynamicUser = true`:

1. Create a static system user/group in `hosts/nixner/postgres.nix` and register the database + role with `ensureDBOwnership = true`.
2. In `hosts/nixner/sites.nix`, set `user`, `after`, `requires`, and `DATABASE_URL`:
   ```nix
   terratracker = {
     domain = "terratracker.niveri.dev";
     binary = "terratracker-server";
     user = "terratracker";
     after = ["postgresql.service"];
     requires = ["postgresql.service"];
     environment = {
       DATABASE_URL = "postgresql://terratracker@/terratracker?host=/run/postgresql";
     };
     sshDeployKeys = [ "..." ];
   };
   ```
   Notice the empty host + `?host=/run/postgresql` query parameter, which instructs `node-postgres` (`pg`) to connect over the local Unix socket using peer auth.

---

## Automated Backups & Off-Site GCS Upload

`hosts/nixner/postgres.nix` enables NixOS's `services.postgresqlBackup`:

- **Schedule:** Daily at `03:30` server time (`startAt = "*-*-* 03:30:00"`).
- **Local artifact:** Compressed SQL dump at `/var/backup/postgresql/<db>.sql.zstd` (`compression = "zstd"`).
- **Off-site upload:** `systemd.services.postgresqlBackup-<db>.serviceConfig.ExecStartPost` runs `postgresql-backup-upload-gcs`, which:
  1. Requests a short-lived OAuth2 access token from the GCE instance metadata server (`http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token`) — **zero static GCP keys stored on disk**.
  2. Uploads the dump via the GCS JSON upload API to:
     ```text
     gs://nixner-postgres-backups/<db>/<db>-YYYY-MM-DDTHHMMSSZ.sql.zstd
     ```

### GCP Prerequisites

If re-provisioning `nixner` or creating a new backup bucket:
- Bucket: `gs://nixner-postgres-backups`
- IAM: Grant the VM's default Compute Engine service account object-creation permission on the bucket (e.g. `roles/storage.objectCreator` — write-only is sufficient for backups so a compromised VM cannot delete/overwrite historical backups, or `roles/storage.objectAdmin` if the VM also needs to list/restore directly).
- Ensure the VM's OAuth access scopes include `https://www.googleapis.com/auth/devstorage.read_write` (or `cloud-platform`).

---

## Operational Runbooks

### Adding a new database and app user

1. Add `"myapp"` to `databases` in `hosts/nixner/postgres.nix`. That creates the database, its role, the system user of the same name, and the daily backup with its GCS upload.
2. Add `postgresqlBackup-myapp` to the `onFailure` hooks in `hosts/nixner/alerting.nix` and to the units that defer a reboot in `hosts/nixner/default.nix`.
3. Wire `user = "myapp"`, `after/requires = ["postgresql.service"]`, and `DATABASE_URL = "postgresql://myapp@/myapp?host=/run/postgresql"` in `hosts/nixner/sites.nix`.

After the rollout, check that the database is there (`sudo -u postgres psql -l`). When PostgreSQL restarts just before systemd has loaded the new units, `postgresql-setup.service` runs in its old version and is then not started again. Its script only creates what is missing, so run the one that is installed now, as `postgres` (restarting the unit instead can take other services down with it):

```bash
S=$(systemctl show postgresql-setup.service -p ExecStart --value | grep -o "path=[^ ;]*" | cut -d= -f2)
sudo -u postgres env PATH=/run/current-system/sw/bin "$S"
```

### Interactive `psql` access

```bash
ssh mn@nixner.niveri.dev

# Connect as the app role (peer auth)
sudo -u terratracker psql -d terratracker

# Connect as PostgreSQL superuser
sudo -u postgres psql
```

### Trigger and verify a manual backup

```bash
# On nixner: trigger backup + GCS upload immediately
sudo systemctl start postgresqlBackup-terratracker.service
journalctl -u postgresqlBackup-terratracker.service -n 50 --no-pager
ls -lh /var/backup/postgresql/

# From workstation (in NixConfig devShell, which includes gcloud)
gcloud storage ls -l gs://nixner-postgres-backups/terratracker/
```

### Restoring from a backup

To restore `terratracker` from either the latest local dump or a GCS snapshot:

1. **Fetch the dump** (skip if using `/var/backup/postgresql/terratracker.sql.zstd` directly):
   ```bash
   # From workstation (or on nixner if it has read access)
   gcloud storage cp gs://nixner-postgres-backups/terratracker/terratracker-<TIMESTAMP>.sql.zstd /tmp/restore.sql.zstd
   scp /tmp/restore.sql.zstd mn@nixner.niveri.dev:/tmp/restore.sql.zstd
   ```
2. **Stop the app** so no connections hold locks on the database:
   ```bash
   ssh mn@nixner.niveri.dev
   sudo systemctl stop site-terratracker.service
   ```
3. **Recreate the database and restore:**
   Note: `services.postgresqlBackup` dumps via `pg_dump --create` (or plain SQL depending on options); inspect the first ~20 lines with `zstdcat /tmp/restore.sql.zstd | head -n 30` first to check whether it starts with `CREATE DATABASE` / `\connect`.
   - **If the dump contains `CREATE DATABASE` / `\connect`:**
     ```bash
     sudo -u postgres psql -c "DROP DATABASE IF EXISTS terratracker;"
     zstdcat /tmp/restore.sql.zstd | sudo -u postgres psql -v ON_ERROR_STOP=1
     sudo -u postgres psql -c "ALTER DATABASE terratracker OWNER TO terratracker;"
     ```
   - **If the dump is table-level SQL only (no `CREATE DATABASE`):**
     ```bash
     sudo -u postgres psql -c "DROP DATABASE IF EXISTS terratracker;"
     sudo -u postgres psql -c "CREATE DATABASE terratracker OWNER terratracker;"
     zstdcat /tmp/restore.sql.zstd | sudo -u terratracker psql -v ON_ERROR_STOP=1 -d terratracker
     ```
4. **Restart the app and verify:**
   ```bash
   sudo systemctl start site-terratracker.service
   journalctl -u site-terratracker.service -n 50 --no-pager
   rm -f /tmp/restore.sql.zstd
   ```

### Upgrading PostgreSQL major versions

Because `services.postgresql.package` is pinned (`pkgs.postgresql_18`), major upgrades are intentional:

1. Stop stateful sites (`sudo systemctl stop site-terratracker.service`).
2. Take a full backup (`sudo -u postgres pg_dumpall | zstd > /tmp/pg18-all.sql.zstd`) and copy it off-host (or trigger `postgresqlBackup-terratracker.service` and confirm in GCS).
3. Move aside the old cluster data directory (`sudo systemctl stop postgresql && sudo mv /var/lib/postgresql/18 /var/lib/postgresql/18.bak`).
4. Bump `services.postgresql.package` in `hosts/nixner/postgres.nix`, push to `NixConfig` `main`, and let `comin` initialize the new data directory (`/var/lib/postgresql/<new>`).
5. Restore from the dump (see above), verify the apps, and remove `/var/lib/postgresql/18.bak`.
