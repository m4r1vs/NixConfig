# `brainix` Dedicated `hey-computer` Server Runbook

`brainix` (`brainix.niveri.dev`) is Marius's dedicated `x86_64-linux` NixOS VM on Google Cloud Platform (`europe-west1-b`, project `nixner`, `e2-standard-2`: 2 vCPU, 8 GiB RAM + zram, 80 GiB `pd-balanced`) hosting the centralized `hey-computer` harness, server-side read-only messaging bridge, the Obsidian vault sync (`livesync-cli`), isolated Meetovo GitLab-only NetBird proxy, coding sandboxes, nightly age-encrypted GCS backups, and Passkey-gated connections dashboard (integrations, device enrollment).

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
| **DNS Records (`niveri.dev`)** | `brainix.niveri.dev`, `hc.niveri.dev` (Passkey-gated connections dashboard), `api.hc.niveri.dev` (mandatory-mTLS API/WSS) |
| **SSH Access** | **IAP-only** (`35.235.240.0/20` → TCP 22; zero public SSH) via `ssh brainix` |
| **Backup Bucket** | `gs://nixner-hc-backups` (nightly `03:30`, `zstd \| age` public-key encrypted, 30-day lifecycle) |
| **Alert Log Stream** | `projects/nixner/logs/brainix-alerts` + HTTPS uptime check `https://hc.niveri.dev/api/v1/auth/status` |
| **OS Deployment** | `comin` follows the branch `deploy-brainix` of `github:m4r1vs/NixConfig`, which CI moves, +2 retention, post-deploy GC, work-aware nightly reboot |
| **Dedicated Users** | `hey-computer` (system user with `linger = true` for `systemd --user` + D-Bus Secret Service), `hc-sandbox` (unprivileged system user isolated under `hc-sandbox.slice`) |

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

## Deploying Updates (`brainix`)

Push `main`. CI builds the system, uploads it to our cache and writes its store path to `deploy-brainix`. `comin` only downloads that path, so nothing is evaluated or compiled on the 2 vCPUs of `brainix`. See [Nix Cache & CI Builds](./NIX-CACHE.md#how-a-push-reaches-a-host).

```bash
nix flake update hey-computer   # for a new version of hey-computer without waiting for the nightly update, then commit flake.lock
git push origin main
gh run watch
nix develop -c ssh brainix 'comin status'
```

### Closure push (without CI)

Only when GitHub Actions or the cache is down: build the closure on an `x86_64-linux` workstation (`worknix`/`desknix`) and copy it over **before** moving the branch yourself. `brainix` then still evaluates the flake, but finds the result in its store. Otherwise it compiles everything (`nix.settings.max-jobs = 1`), which is very slow:

```bash
cd ~/NixConfig
nix build .#nixosConfigurations.brainix.config.system.build.toplevel --out-link /tmp/brainix-toplevel
nix develop -c nix copy --no-check-sigs --to ssh-ng://brainix /tmp/brainix-toplevel
rm -f /tmp/brainix-toplevel
git push origin main && git push --force origin main:deploy-brainix
nix develop -c ssh brainix 'sudo comin fetch && comin status'
```

---

## Isolated NetBird GitLab-Only Container (`containers.nb-gitlab`)

Defined in [`nixos-modules/server/services/netbird-gitlab.nix`](../services/netbird-gitlab.nix):

- Runs `services.netbird` (`NB_MANAGEMENT_URL = "https://netbird.meetovo.dev"`) inside a `systemd-nspawn` container (`nb-gitlab`) with `privateNetwork = true`, `enableTun = true`, `CAP_NET_ADMIN`, and `net.ipv4.ip_forward = 0`.
- Host veth: `10.233.1.1` ↔ Container veth: `10.233.1.2` (`ve-nb-gitlab`).
- Host `/etc/hosts` maps `gitlab.tools.meetovo.dev` → `10.233.1.2`; `/var/lib/hey-computer/.ssh/config` maps `Host gitlab.tools.meetovo.dev` to `10.233.1.2:2222`.
- Container Nginx `stream` listens on `10.233.1.2:443` (SNI-allowlisted TLS passthrough for `gitlab.tools.meetovo.dev` and `*.gitlab.tools.meetovo.dev` only) and `10.233.1.2:2222` (Git SSH forwarder to `gitlab.tools.meetovo.dev:22`).
- Hardened `nb-gitlab-ssh-proxy.service` (`DynamicUser=true`, `Group=hc-sandbox`, `NoNewPrivileges=true`, `ProtectSystem=strict`) exposes `/run/nb-gitlab/ssh.sock` (`0660`, group `hc-sandbox`) forwarding strictly to `10.233.1.2:2222`, wired into `coding.sandbox.vpn_gitlab_proxy_socket` so `hc-sandbox-runner` and isolated coding sandboxes can clone/push Meetovo GitLab repositories without exposing any other IP or port (`SEC-6`, `SEC-7`).
- Neither `brainix` nor any coding sandbox receives any NetBird L3 route (`SEC-6`). Grafana queries remain delegated to `worknix` via `hosts/*` MCP tools.

---

## M3b: Live Server Bring-Up Checklist

### 0. Pre-Push Secrets Rekeying (**BEFORE pushing `NixConfig` to `main`**)

`brainix` must be able to decrypt every `age.secrets.*` entry on first activation (including host-only `gemini-api-key.age`, which is encrypted exclusively for `worknix` and `brainix` host SSH keys — never Marius's user key). Run these four steps **before** pushing `NixConfig` to `main` so `comin` never hits a decryption failure on boot:

1. **Rekey all Marius-encrypted secrets to `brainix`'s host SSH key:**
   ```bash
   cd /home/mn/NixConfig/secrets && agenix -r
   ```
2. **On `worknix`, rekey host-only `gemini-api-key.age` using `worknix`'s host SSH key:**
   ```bash
   cd /home/mn/NixConfig/secrets && sudo agenix -r -i /etc/ssh/ssh_host_ed25519_key
   ```
3. **Create `brainix-keyring-password.age` (auto-enables `hey-computer-keyring.service` right away — or optionally defer until after initial bring-up):**
   Generate a strong single-line random password and save a copy in 1Password:
   ```bash
   cd /home/mn/NixConfig/secrets && agenix -e brainix-keyring-password.age
   ```
   `hosts/brainix/hey-computer.nix` automatically enables `age.secrets.brainix-keyring-password` and `services.hey-computer.headlessKeyring` as soon as `secrets/brainix-keyring-password.age` exists.
4. **Commit & push the rekeyed `.age` files BEFORE `comin` activates `brainix`:**
   ```bash
   cd /home/mn/NixConfig
   git add secrets/*.age
   git commit -m "secrets: rekey for brainix and add brainix-keyring-password"
   git push origin main
   ```

Once pushed, wait until CI has built the system and `comin` has activated it (`gh run watch`, then `ssh brainix 'comin status'`).

### 1. Interactive Service Logins on `brainix`

1. **Isolated Meetovo NetBird (GitLab-only):**
   ```bash
   ssh brainix 'sudo machinectl shell nb-gitlab /run/current-system/sw/bin/netbird up'
   ```
2. **Headless `agy` OAuth (stored inside the boot-unlocked GNOME Keyring):**
   ```bash
   ssh brainix
   sudo -u hey-computer -H bash -lc '
     export XDG_RUNTIME_DIR=/run/user/$(id -u)
     export DBUS_SESSION_BUS_ADDRESS=unix:path=$XDG_RUNTIME_DIR/bus
     agy login --no-browser
     agy login --status
   '
   ```
3. **Claude Code OAuth token (for coding sandboxes):**
   Generate on a desktop with `claude setup-token`, then either paste it into the Dashboard Connections tab or save atomically on `brainix`:
   ```bash
   ssh brainix 'sudo -u hey-computer bash -lc "umask 077 && cat > /var/lib/hey-computer/state/claude-oauth-token"'
   ```
4. **Obsidian vault sync:**
   `livesync-cli.service` stays skipped (no restarts, no alerts) until the vault has been fetched once from the CouchDB on `nixner`. Follow the section "brainix" in [LIVESYNC.md](./LIVESYNC.md).
5. **Google Workspace OAuth (`marius.niveri@gmail.com` and `marius@meetovo.de`):**
   Forward the ephemeral callback port over IAP SSH so the local browser redirects straight into `brainix`:
   ```bash
   ssh -L 18766:127.0.0.1:18766 brainix
   sudo -u hey-computer google-workspace-auth marius.niveri@gmail.com 18766
   sudo -u hey-computer google-workspace-auth marius@meetovo.de 18766
   sudo -u hey-computer google-workspace-auth --status
   ```
6. **WhatsApp & Signal read-only bridge pairing:**
   Once the Dashboard is up, WhatsApp and Signal QR pairing can be done directly in the Dashboard **Connections** tab (`https://hc.niveri.dev/#/connections`). To pair manually via CLI instead, always pass `--config /etc/hey-computer/bridge.toml` (and `--name brainix` for Signal):
   ```bash
   ssh brainix 'sudo -u hey-computer hey-computer-bridge --config /etc/hey-computer/bridge.toml pair whatsapp'
   ssh brainix 'sudo -u hey-computer hey-computer-bridge --config /etc/hey-computer/bridge.toml pair signal --name brainix'
   ```
7. **Optional CLI auth (`gh` & `rmapi`):**
   ```bash
   ssh brainix 'sudo -u hey-computer -H gh auth login'
   ssh brainix 'sudo -u hey-computer -H rmapi'
   ```

### 2. Passkey Bootstrap & Dashboard Login
```bash
ssh brainix 'sudo -u hey-computer hey-computer --socket /run/hey-computer/hey-computer.sock server bootstrap-passkey --label "Primary Passkey"'
```
Open `https://hc.niveri.dev`, complete Passkey registration (1Password / hardware key), and verify `/api/v1/auth/status` plus the Connections health cards (`https://hc.niveri.dev/#/connections`).

### 3. Reconcile GCP Alerting, Uptime Check & Backup Lifecycle
```bash
# Run inside the NixConfig devShell
bash hosts/brainix/gcp-alerting/apply.sh
```

### 4. Enroll Host Nodes (`worknix`, `desknix`, `nixbook`)
Mint a single-use enrollment token per workstation on `brainix`:
```bash
ssh brainix 'sudo -u hey-computer hey-computer --socket /run/hey-computer/hey-computer.sock server enroll-token --name worknix --role host-node'
```
On the workstation (before or right after switching to `mode = "node"`):
```bash
hey-computer enroll --url https://hc.niveri.dev --token "<single-use-token>"
```
Confirm on `brainix`:
```bash
ssh brainix 'sudo -u hey-computer hey-computer --socket /run/hey-computer/hey-computer.sock server devices'
```

---

## M3c: Workstation Cutover, `<60s` Rollback & 48h Secret Retirement

### 1-Line Cutover Flip (`worknix` done → 24h soak → `desknix`/`nixpad` pending)
Status: `nixbook` (macOS) defaults to Host Node mode (`home-manager/home.nix`) and `worknix` already sets `hey-computer.mode = "node"` in `hosts/worknix/default.nix`. `desknix` and `nixpad` still default to local `"daemon"` mode. To cut a workstation over, set (under `home-manager.users.${systemArgs.username}.programs.configured` in its `hosts/<host>/default.nix`):
```nix
hey-computer.mode = "node";
```
Rebuild (`rebuild`), verify:
- `systemctl --user status hey-computer-node.service hey-computer-tts.service` is active
- `hey-computer.service` and `hey-computer-messenger-bridge.service` are absent
- `swaync` `hc-hold-enabled` is `false`
- `hey-computer status` talks seamlessly through the local node socket to `brainix`
- Voice (`npu-dictate`), Rofi (`SUPER+a`), Waybar, and `hosts/list_hosts` on `brainix` all report `worknix` online.

Repeat on `hosts/desknix/default.nix` (and `hosts/nixpad/default.nix`) after 24h clean soak (pending).

### `<60s` Rollback Procedure
Because workstation agenix secrets stay intact throughout M3b and the 48h M3c soak:
1. Revert `hey-computer.mode = "daemon";` (or run `sudo nixos-rebuild switch --rollback`), OR switch back to the previous generation.
2. Start local `systemctl --user start hey-computer.service`.
3. Optionally pause proactive schedules on `brainix` while investigating.

### 48h Soak & Secret Retirement Checklist
Only after 48h of clean centralized operation across `brainix`, `worknix`, `desknix`, and `nixbook`:
- [ ] Confirm `brainix` Morning Brief, Pre-Daily, Pre-Meeting, Evening Wrap-Up, and Newsboat Reload ran cleanly with zero errors.
- [ ] Confirm WhatsApp/Signal read-only bridge, Obsidian sync, and `hc-sandbox-runner` worked cleanly.
- [ ] Remove `worknix` from server-only secrets in `secrets/secrets.nix` (`hey-computer-whatsapp-allow.age`, `hey-computer-signal-allow.age`, `hey-computer-signal-account.age`, `hey-computer-notification-senders.age`, `gemini-api-key.age`; keep `gitlab-pat.age` on `worknix`/`nixbook` and `google-workspace-client-secret.age` only if still needed locally).
- [ ] Rekey with `cd secrets && agenix -r`, remove unused `age.secrets.*` and `configured.geminiKeyProxy` from `hosts/worknix/default.nix`.
- [ ] Clean up stale local `~/.local/state/hey-computer-bridge` on `worknix`.

---

## `nixbook` (`aarch64-darwin`) Onboarding

`home-manager/home.nix` already enables `programs.configured.hey-computer = { enable = true; mode = "node"; };` on `nixbook`:

```bash
# 1. Activate darwin configuration on nixbook
darwin-rebuild switch --flake ~/NixConfig#nixbook

# 2. Mint a single-use enrollment token on brainix
ssh brainix 'sudo -u hey-computer hey-computer --socket /run/hey-computer/hey-computer.sock server enroll-token --name nixbook --role host-node'

# 3. Enroll nixbook & restart the LaunchAgent
hey-computer enroll --url https://hc.niveri.dev --token "<single-use-token>"
launchctl kickstart -k "gui/$(id -u)/org.nix-community.home.hey-computer-node"

# 4. Verify connectivity & presence
hey-computer status
tail -n 30 ~/Library/Logs/hey-computer-node.err.log
```

---

## Security Audit (`verify-sec-audit.sh` — `SEC-1..SEC-10`)

Run the repeatable, non-destructive audit anytime (before cutover, after upgrades, and during soak):

```bash
ssh brainix sudo bash -s < hosts/brainix/verify-sec-audit.sh
```

| Invariant | Verification |
| :--- | :--- |
| **SEC-1** | Mandatory mTLS on `api.hc.niveri.dev`, TLS 1.3 only, loopback-only `8443`/`8444`, key-only `sshd` |
| **SEC-2** | Passkey-gated `hc.niveri.dev`, spoofed mTLS headers rejected, zero `$proxy_add_x_forwarded_for` |
| **SEC-3** | `ca.key` mode `0600` (`hey-computer`), public `ca.crt` mode `0644` with zero private key material |
| **SEC-4** | Automated turns route through `127.0.0.1:8765` (API key); zero `host_exec` on automated turns |
| **SEC-5** | Non-root `NoNewPrivileges=yes`, `ProtectSystem=strict`, `permissions.deny` blocks privileged CLIs |
| **SEC-6** | Zero host NetBird routes, zero `[mcp.grafana]`, `grafana`/`dex` SNI probes fail closed |
| **SEC-7** | `hc-sandbox` user cannot read server state/vault; `hc-sandbox.slice` enforces cgroups v2 caps; `/run/nb-gitlab/ssh.sock` is `0660 hc-sandbox` |
| **SEC-8** | `gemini-api-key` & `brainix-keyring-password` are `0400 root:root`; proxy blocks `Origin` (`403`) |
| **SEC-9** | `/etc/hey-computer/bridge.toml` (`0444`) enforces `read_only = true` & `desktop_dir = ""`; state isolated via `InaccessiblePaths` |
| **SEC-10** | Zero secret patterns in `/nix/store` configs; state/bridge/vault/sandbox dirs strictly mode `0700` |

---

## M6 Operational Drills

### Drill A — Encrypted GCS Backup & Restore Verification
```bash
# 1. Trigger an on-demand backup on brainix
ssh brainix 'sudo systemctl start hey-computer-backup.service && sudo journalctl -u hey-computer-backup.service -n 20 --no-pager'

# 2. Download the latest encrypted archive to a trusted workstation
LATEST=$(gcloud storage ls gs://nixner-hc-backups/brainix/ --project=nixner | sort | tail -n 1)
mkdir -p /tmp/hc-restore-drill && chmod 700 /tmp/hc-restore-drill
gcloud storage cp "$LATEST" /tmp/hc-restore-drill/backup.tar.zst.age --project=nixner

# 3. Decrypt using Marius's SSH private key (1Password / local key) and inspect contents
age -d -i ~/.ssh/id_ed25519 /tmp/hc-restore-drill/backup.tar.zst.age \
  | zstd -d \
  | tar -C /tmp/hc-restore-drill -xf -

# 4. Verify SQLite integrity & critical durable files (and confirm vault/sandboxes excluded)
sqlite3 /tmp/hc-restore-drill/state/history.db 'PRAGMA integrity_check;'
ls -la /tmp/hc-restore-drill/state/pki /tmp/hc-restore-drill/state/proactive
test ! -e /tmp/hc-restore-drill/vault && test ! -e /tmp/hc-restore-drill/hc-sandboxes && echo "PASS: exclusions honored"
rm -rf /tmp/hc-restore-drill
```

### Drill B — Active-Turn Reboot Deferral Verification
```bash
# 1. Verify active-work.lock holds live PID during an active turn (or simulate with a sleep PID)
ssh brainix '
  sudo -u hey-computer bash -lc "sleep 30 & pid=\$!; printf \"%s\n\" \"\$pid\" > /run/hey-computer/active-work.lock; wait \$pid; rm -f /run/hey-computer/active-work.lock" &
  sleep 1
  sudo systemctl start auto-reboot-if-needed.service
  sudo journalctl -u auto-reboot-if-needed.service -n 10 --no-pager
'
# Expect either "No kernel/initrd/module drift" or "active-work.lock holds live PID ...; deferring reboot."
```

### Drill C — Device Revocation (`4403`) & Certificate Auto-Renewal
```bash
# 1. Mint a throwaway test CLI device token and enroll from a workstation into /tmp/hc-test-pki
ssh brainix 'sudo -u hey-computer hey-computer --socket /run/hey-computer/hey-computer.sock server enroll-token --name drill-c-test --role cli'
hey-computer enroll --url https://hc.niveri.dev --token "<tok>" --cert-dir /tmp/hc-test-pki

# 2. Test certificate renewal over mTLS
hey-computer renew-cert --api-url https://api.hc.niveri.dev --cert-dir /tmp/hc-test-pki --json

# 3. Revoke the test device immediately and confirm rejection
DEV_ID=$(ssh brainix 'sudo -u hey-computer hey-computer --socket /run/hey-computer/hey-computer.sock server devices --json' | jq -r '.[] | select(.name=="drill-c-test") | .id')
ssh brainix "sudo -u hey-computer hey-computer --socket /run/hey-computer/hey-computer.sock server revoke $DEV_ID"
# Active WS closes with 4403; subsequent RPC calls with /tmp/hc-test-pki must fail with 401/403.
rm -rf /tmp/hc-test-pki
```

### Drill D — 7-Day Soak & 1-Year E2 CUD Lock-In
Before purchasing a 1-year GCP `e2-standard-2` Committed Use Discount (`europe-west1`) to lock in steady-state hosting savings:
- [ ] 7 consecutive days with zero `service_unhealthy` or `boot_rollback` alerts in `projects/nixner/logs/brainix-alerts`.
- [ ] 7 consecutive nightly encrypted backups present in `gs://nixner-hc-backups/brainix/`.
- [ ] Peak RAM + zram headroom confirmed comfortable under concurrent proactive + sandbox coding workloads (`free -h`, `zramctl`).
- [ ] `verify-sec-audit.sh` passes with `FAIL=0` and `WARN=0`.
- [ ] `https://hc.niveri.dev/api/v1/auth/status` uptime check shows 100% pass rate across all 3 GCP regions.

---

## Alerting & Log Inspection

```bash
gcloud logging read 'logName="projects/nixner/logs/brainix-alerts"' --project=nixner --limit=20
```
