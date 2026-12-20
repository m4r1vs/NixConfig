# `brainix` Dedicated `hey-computer` Server Runbook

`brainix` (`brainix.niveri.dev`) is Marius's dedicated `x86_64-linux` NixOS VM on Google Cloud Platform (`europe-west1-b`, project `nixner`, `e2-standard-2`: 2 vCPU, 8 GiB RAM + zram, 80 GiB `pd-balanced`) hosting the centralized `hey-computer` harness, server-side read-only messaging bridge, `obsidian-headless` sync, isolated Meetovo GitLab-only NetBird proxy, coding sandboxes, and Passkey-gated web dashboard/PWA.

Public web apps, authoritative BIND DNS, and PostgreSQL 18 remain isolated on **`nixner`**.

See also:
- [Server & Deployment Architecture (`DEPLOYMENT.md`)](./DEPLOYMENT.md) — `nixner` architecture
- [Off-Host Alerting (`ALERTING.md`)](./ALERTING.md) — GCP Cloud Monitoring pattern

---

## Key Specifications

| Item | Value |
| :--- | :--- |
| **GCP Project / Zone** | `nixner` / `europe-west1-b` |
| **Machine Type / Disk** | `e2-standard-2` (2 vCPU, 8 GiB RAM + zram), 80 GiB `pd-balanced` |
| **Static IPv4** | `brainix-ip` (`STANDARD` tier, see `flake.nix` `systemArgs.ipv4`) |
| **DNS Records (`niveri.dev`)** | `brainix.niveri.dev`, `hc.niveri.dev` (dashboard/PWA), `api.hc.niveri.dev` (mTLS API/WSS) |
| **SSH Access** | **IAP-only** (`35.235.240.0/20` → TCP 22; zero public SSH) via `ssh brainix` |
| **Backup Bucket** | `gs://nixner-hc-backups` (uniform bucket-level access, public access prevention) |
| **Alert Log Stream** | `projects/nixner/logs/brainix-alerts` |
| **OS Deployment** | `comin` polling `github:m4r1vs/NixConfig` (`main`), +2 retention, post-deploy GC |
| **Dedicated Users** | `hey-computer` (normal user with `linger = true` for `systemd --user` + D-Bus Secret Service), `hc-sandbox` (system user for isolated coding sandboxes under `hc-sandbox.slice`) |

---

## Network & Firewall

- **GCP Firewall (target tag `brainix`):**
  - `brainix-allow-iap-ssh`: TCP `22` strictly from `35.235.240.0/20`
  - `brainix-allow-http-https`: TCP `80`, `443` from `0.0.0.0/0`
  - `brainix-allow-icmp`: ICMP from `0.0.0.0/0`
- **SSH via IAP:**
  `home-manager/modules/ssh.nix` configures `Host brainix` with `ProxyCommand gcloud compute start-iap-tunnel brainix %p --listen-on-stdin --project=nixner --zone=europe-west1-b --quiet`.
  No public TCP 22 rule exists for `brainix`.

---

## Isolated NetBird GitLab-Only Container (`containers.nb-gitlab`)

Defined in [`nixos-modules/server/services/netbird-gitlab.nix`](../services/netbird-gitlab.nix):

- Runs `services.netbird` (`NB_MANAGEMENT_URL = "https://netbird.meetovo.dev"`) inside a `systemd-nspawn` container (`nb-gitlab`) with `privateNetwork = true`, `enableTun = true`, `CAP_NET_ADMIN`, and `net.ipv4.ip_forward = 0`.
- Host veth: `10.233.1.1` ↔ Container veth: `10.233.1.2` (`ve-nb-gitlab`, 12 chars to stay within Linux's 15-char `IFNAMSIZ` limit).
- Host `/etc/hosts` maps `gitlab.tools.meetovo.dev` → `10.233.1.2`.
- Container Nginx `stream` listens on `10.233.1.2:443` (SNI-allowlisted TLS passthrough for `gitlab.tools.meetovo.dev` and `*.gitlab.tools.meetovo.dev` only) and `10.233.1.2:2222` (Git SSH forwarder to `gitlab.tools.meetovo.dev:22`).
- Neither `brainix` nor any coding sandbox receives any NetBird L3 route, preventing access to Grafana, Dex, peer IPs, or arbitrary internal Meetovo subnets.

---

## Milestone M0 PoC Verification Commands

Once `brainix` is booted and DNS is live on `nixner`:

### 1. Headless `agy` OAuth (Secret Service) & API-Key Split
```bash
ssh brainix
sudo -u hey-computer -H bash -lc '
  export XDG_RUNTIME_DIR=/run/user/$(id -u)
  export DBUS_SESSION_BUS_ADDRESS=unix:path=$XDG_RUNTIME_DIR/bus
  agy login --no-browser
  agy login --status
'
```
*(In M3, `gnome-keyring-daemon` will be unlocked non-interactively via a boot `LoadCredential` secret managed by `agenix`.)*

### 2. `claude-agent-acp` with `CLAUDE_CODE_OAUTH_TOKEN` inside `bwrap`
Generate a token on a desktop machine with `claude setup-token`, then test inside `bwrap`:
```bash
ssh brainix
echo '{"hasCompletedOnboarding": true}' > /tmp/claude-test.json
bwrap --ro-bind /nix/store /nix/store --proc /proc --dev /dev --tmpfs /tmp \
  --setenv HOME /tmp --setenv CLAUDE_CODE_OAUTH_TOKEN "<token>" \
  claude --version
```

### 3. `obsidian-headless` Continuous Sync
```bash
ssh brainix
sudo -u hey-computer -H bash -lc '
  cd /var/lib/hey-computer/vault
  ob login
  ob sync-list-remote
  ob sync-setup --vault "Marius'\'' Remote Vault"
  ob sync
'
```

### 4. `containers.nb-gitlab` & SEC-6 Containment Check
```bash
ssh brainix
sudo machinectl shell nb-gitlab /run/current-system/sw/bin/netbird up
# Verify host has zero NetBird routes:
ip route
# Verify GitLab works via SNI proxy:
curl -fsS -I https://gitlab.tools.meetovo.dev/users/sign_in | head -n 5
# Verify non-GitLab Meetovo services fail closed (must fail!):
curl -sS --max-time 5 --resolve grafana.tools.meetovo.dev:443:10.233.1.2 https://grafana.tools.meetovo.dev/ || echo "PASS: grafana blocked"
curl -sS --max-time 5 --resolve dex.tools.meetovo.dev:443:10.233.1.2 https://dex.tools.meetovo.dev/ || echo "PASS: dex blocked"
```

---

## Alerting & Reconciling GCP Policies

```bash
# Run inside the NixConfig devShell
bash hosts/brainix/gcp-alerting/apply.sh
```

Inspect logs:
```bash
gcloud logging read 'logName="projects/nixner/logs/brainix-alerts"' --project=nixner --limit=20
```
