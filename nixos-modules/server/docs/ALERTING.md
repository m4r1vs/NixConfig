# Off-Host Alerting & Billing Protection (`nixner`)

`nixner` delegates alert evaluation and email delivery to **Google Cloud Monitoring & Cloud Logging** so alerts still fire if the VM itself goes down, freezes, or fails to reboot — at **$0/month** within GCP's Always Free tiers.

See also:
- [Server & Deployment Architecture (`DEPLOYMENT.md`)](./DEPLOYMENT.md) — `comin` GitOps, auto-reboot, and disk/logging budgets
- [Hosting Bun/SvelteKit Apps (`BUN-APPS.md`)](./BUN-APPS.md) — site units and graceful shutdown
- [PostgreSQL & GCS Backups (`POSTGRES.md`)](./POSTGRES.md) — database layout and backup runbooks

---

## Architecture

- **Zero-daemon event emitter ([`hosts/nixner/alerting.nix`](../../../hosts/nixner/alerting.nix)):** Uses `gcp-log-event` (`curl` + `jq` + GCE metadata server OAuth token — zero static GCP keys, 0 MiB resident RAM, <1 MiB/month Cloud Logging ingestion) to write structured JSON entries to `projects/nixner/logs/nixner-alerts`.
  - **`comin` failures:** `nixner-health-check.timer` reads `comin status --json` every 2 minutes and reports evaluation, build (which includes the download from our cache), deployment and fetch errors once each. A failed build in CI raises no alert here: the server just keeps its system.
  - **Unhealthy services:** `OnFailure` hooks on critical batch/timer units (`postgresqlBackup-terratracker`, `auto-reboot-if-needed`, `nix-optimise`, `boot-health-check`, `livesync-couchdb-provision`, `niks3-gc`, `nix-cache-size-check`) plus `nixner-health-check.timer` (every 2 min) watching `systemctl --failed`, crash-looping `activating` units (`NRestarts >= 2`), and required active services.
  - **Reboot rollback:** `boot-rollback-check.service` runs on every boot and alerts (`CRITICAL`) if any `/boot/loader/entries/*+0*.conf` exhausted boot-counting entry exists or if `/run/booted-system` differs from `/nix/var/nix/profiles/system-profiles/comin`.
- **Off-host GCP policies ([`hosts/nixner/gcp-alerting/`](../../../hosts/nixner/gcp-alerting/)):**
  - **5 HTTPS Uptime Checks** (1-min period, 3 regions: `europe`, `usa-virginia`, `usa-oregon`, TLS verification, `2xx` after redirect following) on `marius.niveri.dev`, `josis.art`, `terratracker.niveri.dev`, `niveri.de`, and `nix-cache.niveri.dev`. Alert triggers after 3 consecutive minutes failing across >1 region (zero false positives during 27s nightly reboots; catches VM death, failed reboots, Nginx/Bun outages, DNS breakage, and TLS errors).
  - **3 Log-Based Alerts** matching `comin_failed`, `service_unhealthy`, and `boot_rollback` in `projects/nixner/logs/nixner-alerts` (rate-limited to 1 notification per 5 min, auto-closed after 24h).
  - **Network Egress Spike Alert** on GCP's built-in free hypervisor metric `compute.googleapis.com/instance/network/sent_bytes_count` (`>200 KB/s` sustained for 5m **OR** `>2 GiB` in 1 hour; downloads from the [Nix cache](./NIX-CACHE.md) come from Cloudflare and do not count). Standard Tier egress in `europe-west1` is free up to 200 GiB/month and `$0.085/GiB` above that.
  - **Cloud Billing Budget:** €100/month scoped to project `nixner`, emailing at 50%, 80%, 100% actual spend and 100% forecasted spend.

---

## Operations & Runbooks

### Reconcile GCP policies, uptime checks, and budget

```bash
# Run inside the NixConfig devShell (which provides gcloud + jq)
bash hosts/nixner/gcp-alerting/apply.sh
```

### Send a synthetic test alert

```bash
ssh mn@nixner.niveri.dev \
  'gcp-log-event ERROR service_unhealthy "[TEST] Synthetic alert verification" "{\"unit\":\"test.service\"}"'
```

### Inspect recent alert entries in Cloud Logging

```bash
gcloud logging read 'logName="projects/nixner/logs/nixner-alerts"' --project=nixner --limit=20
```
