# Server & Deployment Architecture (`nixner`)

`nixner` (`nixner.niveri.dev`) is a single `x86_64-linux` NixOS VM on Google Cloud Platform (`e2-medium`, 4 GB RAM, 50 GB disk; static IPv4 defined in `flake.nix` under `systemArgs.ipv4`) hosting the personal web applications, authoritative DNS, local PostgreSQL database, [Nix cache](./NIX-CACHE.md) and the CouchDB of the [Obsidian vault sync](./LIVESYNC.md).

The server splits state and updates into **two independent deployment planes**:

```mermaid
flowchart LR
  subgraph GitOps["OS & Infra Plane (GitOps)"]
    NC["NixConfig (GitHub main)"] -->|"CI builds, writes store path to deploy-nixner"| Comin["comin on nixner"]
    Comin -->|"download, switch + GC (+2 gens)"| NixOS["NixOS System (nginx, BIND, postgres, systemd)"]
  end

  subgraph PushDeploy["App Plane (CI Push-Deploy)"]
    App["App Repo (GitLab default branch)"] -->|"nix build .#default"| CI["GitLab CI (nixos/nix)"]
    CI -->|"nix copy ssh-ng://deploy@nixner"| Store["/nix/store on nixner"]
    CI -->|"ssh deploy@nixner 'activate <path>'"| Wrapper["deploy-site-<name> wrapper"]
    Wrapper -->|"nix-env --set (+2 gens) + sudo systemctl restart"| Unit["site-<name>.service (Unix socket)"]
  end

  Unit -->|"http://unix:/run/site-<name>/server.sock"| Nginx["Nginx (TLS/ACME + Brotli)"]
```

- **OS & Infrastructure (pull / GitOps):** Pushing to `NixConfig` `main` makes CI build the closure and write its store path to `deploy-nixner`. [`comin`](https://github.com/m4r1vs/comin) (our fork) on `nixner` follows that branch (checked every 15 seconds), downloads the closure from [our cache](./NIX-CACHE.md) and activates it. It does not evaluate or build anything, except after a [deployment without CI](./NIX-CACHE.md#deploy-a-server-without-ci).
- **Web Applications (push / CI):** App repositories are **not** flake inputs to `NixConfig`. Pushing to an app's default branch builds its Nix derivation in CI, copies the closure to `nixner` over SSH (`nix copy`), and switches its profile symlink via a restricted `deploy` wrapper.

See also:
- [Hosting Bun/SvelteKit Apps (`bun-sites`)](./BUN-APPS.md) — module options, Nix packaging patterns, and onboarding a new site
- [Nix Cache & CI Builds](./NIX-CACHE.md) — CI builds every closure, private cache on Cloudflare R2
- [PostgreSQL & GCS Backups](./POSTGRES.md) — database layout, peer auth, automated backups, and restore runbooks
- [Off-Host Alerting & Billing Protection](./ALERTING.md) — GCP Cloud Monitoring uptime checks, log-based alerts, egress spike alerts, and billing budget

---

## Host Layout (`hosts/nixner/`)

| File | Responsibility |
| :--- | :--- |
| [`hosts/nixner/default.nix`](../../../hosts/nixner/default.nix) | `comin` GitOps (loopback metrics exporter) + post-deploy GC, guarded nightly auto-reboot (`04:30`) + `systemd-boot` boot counting & `softdog` watchdog, `configured.server.enable`, `zramSwap`, slim closure settings, passwordless `wheel` sudo |
| [`hosts/nixner/alerting.nix`](../../../hosts/nixner/alerting.nix) | Zero-daemon `gcp-log-event` emitter (`entries:write` via GCE metadata OAuth), 2-min service/`comin` health check, `OnFailure` hooks, and boot-rollback detector |
| [`hosts/nixner/gcp-alerting/`](../../../hosts/nixner/gcp-alerting/) | Reproducible GCP Cloud Monitoring policy JSONs + idempotent `apply.sh` (uptime checks, log-based alerts, egress spike alert, €100/mo billing budget) |
| [`hosts/nixner/nix-cache.nix`](../../../hosts/nixner/nix-cache.nix) | niks3, the private Nix cache for all our hosts, with its data on Cloudflare R2 (see [NIX-CACHE.md](./NIX-CACHE.md)) |
| [`hosts/nixner/livesync.nix`](../../../hosts/nixner/livesync.nix) | CouchDB for the Obsidian vault sync (see [LIVESYNC.md](./LIVESYNC.md)) |
| [`hosts/nixner/hardware-configuration.nix`](../../../hosts/nixner/hardware-configuration.nix) | `headless` + `qemu-guest` profiles, `boot.growPartition`, `softdog` watchdog module, serial console (`ttyS0`), DHCP (`noarp`) with `ens4` MTU `1460` (GCP VPC default) |
| [`hosts/nixner/disks.nix`](../../../hosts/nixner/disks.nix) | `disko` GPT layout on `/dev/sda` (500 MiB vfat `/boot` ESP + ext4 `/`) |
| [`hosts/nixner/dns.nix`](../../../hosts/nixner/dns.nix) | Authoritative IPv4 BIND zones (`niveri.dev`, `niveri.de`, `josis.art`) via [`bind.nix`](../services/bind.nix) with Hurricane Electric secondaries (`ns2-5.he.net`) |
| [`hosts/nixner/sites.nix`](../../../hosts/nixner/sites.nix) | Push-deployed Bun/SvelteKit sites via [`bun-sites.nix`](../services/bun-sites.nix) |
| [`hosts/nixner/postgres.nix`](../../../hosts/nixner/postgres.nix) | Pinned PostgreSQL 18 (Unix socket only), app system users, and daily zstd backups uploaded to GCS |

Reusable server modules live in [`nixos-modules/server/`](../). `nixner` currently enables `configured.server` (OpenSSH key-only on port 22, `fail2ban`, `pkgs.ghostty.terminfo`), `configured.server.services.bind`, `configured.server.services.bun-sites`, and `configured.server.services.livesync-couchdb`. Other reusable modules (`acme.nix`, `gitlab-runner.nix`, `minecraft.nix`) remain available but are not currently enabled on `nixner`.

---

## Active Sites

| Site | Primary Domain | Redirect Domains (301) | Binary | Service User | Database | Repo |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| `homepage` | `marius.niveri.dev` | `niveri.dev`, `niveri.de`, `marius.niveri.de` | `homepage-server` | `DynamicUser` | — | `gitlab:m4r1vs/homepage` |
| `josis-art` | `josis.art` | `www.josis.art` | `josis-art` | `DynamicUser` | — | `github:m4r1vs/Josis-Art` / `gitlab:m4r1vs/JosisArt` |
| `terratracker` | `terratracker.niveri.dev` | — | `terratracker-server` | `terratracker` | `terratracker` (PostgreSQL 18) | `gitlab:m4r1vs/TerraTracker` |
| `ccc-stremio` | `ccc-stremio.niveri.dev` | — | `ccc-stremio` | `DynamicUser` | — | `github:m4r1vs/ccc-media-stremio-addon` |
| `stremio-watchlist` | `watchlist.niveri.dev` | — | `stremio-watchlist` | `watchlist` | `watchlist` (PostgreSQL 18) | `github:m4r1vs/stremio-watchlist` |

---

## Push-Deploy Security Model

`bun-sites.nix` creates a system user `deploy` (listed in `nix.settings.trusted-users`) with no interactive shell access for CI keys:

1. **Per-site forced SSH command:** Each public key in `sites.<name>.sshDeployKeys` is written to `deploy`'s `authorized_keys` as:
   ```text
   restrict,command="/nix/store/...-deploy-site-<name>" <ssh-ed25519 ...>
   ```
   `restrict` disables port forwarding, X11, agent forwarding, and PTY allocation.
2. **Strict command allowlist:** `deploy-site-<name>` accepts only three `SSH_ORIGINAL_COMMAND` forms:
   - `nix-daemon --stdio` (for `nix copy --to ssh-ng://...`)
   - `nix-store --serve --write` (legacy `ssh://` protocol)
   - `activate <store_path>`
3. **Path & binary validation:** `activate` checks that `<store_path>` matches `^/nix/store/[0-9a-z]{32}-[A-Za-z0-9._+-]+$` and that `<store_path>/bin/<site.binary>` is executable.
4. **Scoped profile & sudo:** `activate` updates only `/nix/var/nix/profiles/sites/<name>` (keeping 2 generations for rollback/GC rooting) and invokes `sudo systemctl restart site-<name>.service`, which is the only `NOPASSWD` sudo command allowed for `deploy`.

A compromised CI key for one app can only upload Nix store paths and switch/restart **its own** site unit.

---

## Disk & Memory Budget

`nixner` runs on a small VM (4 GB RAM, 50 GB disk), so the NixOS config keeps store growth bounded automatically:

- **`comin` retention:** Keeps 2 boot/successful/any generations (`hosts/nixner/default.nix`).
- **Post-deploy GC (`comin-post-deploy-gc`):** After every successful `comin` switch, prunes `/nix/var/nix/profiles/system-profiles/comin` to `+2`, `/nix/var/nix/profiles/system` to `+1`, and runs `nix-collect-garbage`.
- **Site GC roots:** Each site under `/nix/var/nix/profiles/sites/<name>` keeps `+2` generations (current + 1 rollback), so `comin`'s GC never collects active or previous app releases.
- **Closure slimming:** Non-dev server hosts omit heavy developer toolchains (gated behind `host.isDev`), disable flake registry pinning and HTML/info manuals, and run bare `neovim-unwrapped`.
- **Memory safety:** `zramSwap.enable = true` prevents OOM kills, above all when `comin` has to evaluate after a deployment without CI.
- **Bounded 30-day logging:** `configured.server` caps `journald` at 30 days (`MaxRetentionSec=30day`, `MaxFileSec=1day`, `SystemMaxUse=4G`, `SystemKeepFree=5G`, ZSTD compression), and `bun-sites.nix` rotates Nginx's `detailed` access log daily for 30 days (`maxsize=100M`, gzipped). Structured/audit logging is enabled across `nginx` (`info` + `detailed` access log), `bind` (`security` and `rate-limit` categories), `postgresql` (connections, slow queries >200ms, DDL, lock waits, checkpoints), `fail2ban`, and `sshd` (`VERBOSE`).

## Automated Reboots & Boot Assessment

When `comin` activates a generation with a new kernel, initrd, or kernel modules, `nixner` applies it automatically without mid-day interruptions:

- **Nightly timer (`auto-reboot-if-needed.timer`, `04:30` Europe/Berlin):** Safely after the `03:30` PostgreSQL backup and `04:00` `nix-optimise` run. Reboots only if `/run/booted-system/{kernel,initrd,kernel-modules}` differs from `/run/current-system/...` **and** `comin`, backups, `nix-optimise`, `nh-clean`, ACME renewals, and `deploy` CI pushes are all idle.
- **Automatic rollback (`systemd-boot` boot counting):** `boot.loader.systemd-boot.bootCounting.enable = true` writes `+3` counters on new entries. `boot-health-check.service` gates `boot-complete.target` on `network-online.target`, `sshd.service`, and `nginx.service` before `systemd-bless-boot.service` marks the entry good; if a boot fails 3 times, `systemd-boot` rolls back to the previous `comin` generation.
- **Watchdog:** `softdog` + `RuntimeWatchdogSec = "60s"` recovers from userspace/systemd lockups (GCP `e2-medium` exposes no hardware WDAT watchdog).

---

## DNS (`hosts/nixner/dns.nix`)

`nixner` runs an authoritative-only IPv4 BIND server (`recursion no`, response rate limiting, minimal responses, build-time `named-checkconf -z` validation) serving `niveri.dev`, `niveri.de`, and `josis.art`.

- **Secondary DNS:** Hurricane Electric (`ns2.he.net`–`ns5.he.net`) pulls AXFR from `216.218.133.2` and receives `NOTIFY` on `216.218.130.2` (required for DENIC `.de` multi-NS compliance).
- **SOA serials:** Always bump the zone's SOA serial (`YYYYMMDDNN`, e.g. `2026121002` → `2026121003`) whenever editing records in `hosts/nixner/dns.nix`, otherwise Hurricane Electric secondaries will not pull the updated zone.
- **Abuse mitigation:** `bind.nix` enables `fail2ban` jails (`named-refused-udp` and `named-refused-tcp`) with progressive `bantime-increment` up to `168h`, exempting loopback and the HE slave IPs.

---

## Operations & Runbooks

### Check OS GitOps (`comin`) status

```bash
ssh mn@nixner.niveri.dev
comin status
journalctl -u comin -n 100 --no-pager
```

If a push does not arrive, look at the build first (`gh run list` in `NixConfig`): the server keeps its system until CI has succeeded.

### Inspect logs and service health

```bash
systemctl status site-homepage site-josis-art site-terratracker nginx bind postgresql
journalctl -u site-terratracker -n 100 -f
journalctl -u nginx -n 50 --no-pager
```

### Roll back a site deployment

Each site keeps its previous generation under `/nix/var/nix/profiles/sites/<name>`:

```bash
# List generations
nix-env -p /nix/var/nix/profiles/sites/<name> --list-generations

# Roll back to the previous generation and restart
sudo -u deploy nix-env -p /nix/var/nix/profiles/sites/<name> --rollback
sudo systemctl restart site-<name>.service
```

### Manual push-deploy from a workstation

If GitLab CI is unavailable (requires an `x86_64-linux` build host or remote builder and a valid site deploy key):

```bash
nix build .#default
STORE_PATH=$(readlink -f result)
export NIX_SSHOPTS="-i /path/to/id_deploy"
nix copy --no-check-sigs --to ssh-ng://deploy@nixner.niveri.dev "$STORE_PATH"
ssh $NIX_SSHOPTS deploy@nixner.niveri.dev "activate $STORE_PATH"
```

### Initial provisioning & host-key rotation

`nixner` was provisioned onto the GCP VM using `nixos-anywhere` with `hosts/nixner/disks.nix` (`disko`). If the VM is ever rebuilt from scratch and gets a new SSH host key:

1. Read the new Ed25519 host key (`ssh-keyscan -t ed25519 nixner.niveri.dev`).
2. Update `DEPLOY_HOST_KEY` in every app repository's `.gitlab-ci.yml`.
3. Re-trigger each app's `deploy-nixner` CI job (since `/nix/var/nix/profiles/sites/*` lives on the host disk, sites stay dormant via `ConditionPathExists` until their first push-deploy).
4. Restore PostgreSQL databases from `gs://nixner-postgres-backups/` (see [POSTGRES.md](./POSTGRES.md#restoring-from-a-backup)).
