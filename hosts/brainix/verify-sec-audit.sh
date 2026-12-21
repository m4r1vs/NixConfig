#!/usr/bin/env bash
# Repeatable, non-destructive SEC-1..SEC-10 security audit for `brainix`.
#
# Run on `brainix` as root (e.g. `ssh brainix sudo bash -s < hosts/brainix/verify-sec-audit.sh`).
# Never prints secrets, tokens, or private keys (`SEC-10`).
set -uo pipefail

API_DOMAIN="${API_DOMAIN:-api.hc.niveri.dev}"
DASH_DOMAIN="${DASH_DOMAIN:-hc.niveri.dev}"
SOCKET="${HEY_COMPUTER_SOCKET:-/run/hey-computer/hey-computer.sock}"

PASS=0
FAIL=0
WARN=0

pass() {
  PASS=$((PASS + 1))
  printf '[PASS] %s\n' "$1"
}

fail() {
  FAIL=$((FAIL + 1))
  printf '[FAIL] %s\n' "$1" >&2
}

warn() {
  WARN=$((WARN + 1))
  printf '[WARN] %s\n' "$1"
}

find_unit_config_path() {
  local unit="$1"
  local exec_line
  exec_line=$(systemctl show "$unit" -p ExecStart --value 2>/dev/null || true)
  printf '%s\n' "$exec_line" | grep -oE '/nix/store/[^ ;]+' | grep -E 'config\.toml|bridge\.toml|nginx\.conf' | head -n 1 || true
}

HC_CONFIG=$(find_unit_config_path hey-computer.service)
BRIDGE_CONFIG=$(find_unit_config_path hey-computer-messenger-bridge.service)
if [ -z "$BRIDGE_CONFIG" ] && [ -f /etc/hey-computer/bridge.toml ]; then
  BRIDGE_CONFIG=$(readlink -f /etc/hey-computer/bridge.toml 2>/dev/null || printf '/etc/hey-computer/bridge.toml')
fi
NGINX_CONFIG=$(readlink -f /etc/nginx/nginx.conf 2>/dev/null || find_unit_config_path nginx.service)

echo "=== brainix SEC-1..SEC-10 Security Audit ==="
echo "API:       https://${API_DOMAIN}"
echo "Dashboard: https://${DASH_DOMAIN}"
echo ""

# ---------------------------------------------------------------------------
# SEC-1: Mandatory mTLS on API surface & TLS 1.3 only
# ---------------------------------------------------------------------------
echo "--- SEC-1: Mandatory mTLS & TLS 1.3 ---"

api_code=$(curl -sS --max-time 8 -o /dev/null -w '%{http_code}' "https://${API_DOMAIN}/v1/rpc" 2>/dev/null || echo "000")
if [ "$api_code" = "000" ] || [ "$api_code" = "400" ] || [ "$api_code" = "495" ] || [ "$api_code" = "496" ] || [ "$api_code" = "401" ] || [ "$api_code" = "403" ]; then
  pass "SEC-1: Unauthenticated ${API_DOMAIN}/v1/rpc rejected (status=${api_code})"
else
  fail "SEC-1: Unauthenticated ${API_DOMAIN}/v1/rpc returned unexpected HTTP ${api_code}"
fi

if curl -sS --max-time 8 --tls-max 1.2 "https://${DASH_DOMAIN}/api/v1/auth/status" >/dev/null 2>&1; then
  fail "SEC-1: ${DASH_DOMAIN} accepted TLS 1.2 (must enforce TLS 1.3 only)"
else
  pass "SEC-1: ${DASH_DOMAIN} rejects TLS 1.2 (TLS 1.3 enforced)"
fi

if curl -sS --max-time 8 --tls-max 1.2 "https://${API_DOMAIN}/v1/rpc" >/dev/null 2>&1; then
  fail "SEC-1: ${API_DOMAIN} accepted TLS 1.2 (must enforce TLS 1.3 only)"
else
  pass "SEC-1: ${API_DOMAIN} rejects TLS 1.2 (TLS 1.3 enforced)"
fi

if ss -tln | grep -E ':(8443|8444)\b' | grep -qvE '127\.0\.0\.1:(8443|8444)'; then
  fail "SEC-1: Backend port 8443 or 8444 bound to non-loopback address"
else
  pass "SEC-1: Backend ports 8443/8444 bound strictly to loopback (or not exposed externally)"
fi

if [ -n "$NGINX_CONFIG" ] && grep -q 'ssl_verify_client on;' "$NGINX_CONFIG" && grep -q 'ssl_protocols TLSv1.3;' "$NGINX_CONFIG"; then
  pass "SEC-1: Nginx enforces ssl_verify_client on + TLSv1.3"
else
  fail "SEC-1: Nginx config missing ssl_verify_client on or ssl_protocols TLSv1.3 (${NGINX_CONFIG:-missing})"
fi

if sshd -T 2>/dev/null | grep -qi '^passwordauthentication no$' && sshd -T 2>/dev/null | grep -qi '^permitrootlogin no$'; then
  pass "SEC-1: sshd enforces key-only auth and disables root login"
else
  fail "SEC-1: sshd does not enforce PasswordAuthentication no + PermitRootLogin no"
fi

# ---------------------------------------------------------------------------
# SEC-2: Passkey-gated Dashboard & Zero Shared Auth Surface
# ---------------------------------------------------------------------------
echo "--- SEC-2: Passkey Dashboard & Zero Shared Auth Surface ---"

auth_status_code=$(curl -sS --max-time 8 -o /dev/null -w '%{http_code}' "https://${DASH_DOMAIN}/api/v1/auth/status" 2>/dev/null || echo "000")
if [ "$auth_status_code" = "200" ]; then
  pass "SEC-2: ${DASH_DOMAIN}/api/v1/auth/status reachable (HTTP 200)"
else
  warn "SEC-2: ${DASH_DOMAIN}/api/v1/auth/status returned HTTP ${auth_status_code} (expected 200 once live)"
fi

spoof_code=$(curl -sS --max-time 8 -o /dev/null -w '%{http_code}' \
  -X POST \
  -H 'Content-Type: application/json' \
  -H 'X-SSL-Client-Verify: SUCCESS' \
  -H 'X-SSL-Client-Cert: forged' \
  -d '{"type":"status"}' \
  "https://${DASH_DOMAIN}/api/v1/rpc" 2>/dev/null || echo "000")
if [ "$spoof_code" = "401" ] || [ "$spoof_code" = "403" ]; then
  pass "SEC-2: Dashboard rejects spoofed mTLS headers without Passkey session (HTTP ${spoof_code})"
else
  fail "SEC-2: Dashboard /api/v1/rpc returned HTTP ${spoof_code} with spoofed headers"
fi

if [ -n "$NGINX_CONFIG" ] && ! grep -q '\$proxy_add_x_forwarded_for' "$NGINX_CONFIG"; then
  pass "SEC-2: Nginx uses X-Forwarded-For \$remote_addr (no XFF spoofing via \$proxy_add_x_forwarded_for)"
else
  fail "SEC-2: Nginx config references \$proxy_add_x_forwarded_for"
fi

# ---------------------------------------------------------------------------
# SEC-3: Private CA & Public Cert Export Hygiene
# ---------------------------------------------------------------------------
echo "--- SEC-3: Private CA & Cert Hygiene ---"

if [ -f /var/lib/hey-computer-ca/ca.crt ]; then
  ca_mode=$(stat -c '%a' /var/lib/hey-computer-ca/ca.crt)
  if [ "$ca_mode" = "644" ] && grep -q 'BEGIN CERTIFICATE' /var/lib/hey-computer-ca/ca.crt && ! grep -q 'PRIVATE KEY' /var/lib/hey-computer-ca/ca.crt; then
    pass "SEC-3: /var/lib/hey-computer-ca/ca.crt is mode 0644 public cert only"
  else
    fail "SEC-3: /var/lib/hey-computer-ca/ca.crt failed mode/content check (mode=${ca_mode})"
  fi
else
  warn "SEC-3: /var/lib/hey-computer-ca/ca.crt not initialized yet"
fi

if [ -f /var/lib/hey-computer/state/pki/ca.key ]; then
  key_meta=$(stat -c '%a %U:%G' /var/lib/hey-computer/state/pki/ca.key)
  if [ "$key_meta" = "600 hey-computer:hey-computer" ]; then
    pass "SEC-3: ca.key permissions strictly 0600 hey-computer:hey-computer"
  else
    fail "SEC-3: ca.key has unsafe permissions/ownership (${key_meta})"
  fi
else
  warn "SEC-3: /var/lib/hey-computer/state/pki/ca.key not initialized yet"
fi

if [ -e /var/lib/hey-computer-ca/ca.key ]; then
  fail "SEC-3: ca.key leaked into public /var/lib/hey-computer-ca directory"
else
  pass "SEC-3: No private key under /var/lib/hey-computer-ca"
fi

# ---------------------------------------------------------------------------
# SEC-4: Automated-Turn Isolation (No host_exec / No OAuth Reuse)
# ---------------------------------------------------------------------------
echo "--- SEC-4: Automated-Turn Isolation ---"

if [ -n "$HC_CONFIG" ] && grep -q 'base_url = "http://127\.0\.0\.1:8765"' "$HC_CONFIG"; then
  pass "SEC-4: Automated work routes through loopback gemini-key-proxy (127.0.0.1:8765)"
else
  fail "SEC-4: Server config missing automation.base_url = http://127.0.0.1:8765"
fi

if [ -S "$SOCKET" ] && command -v hey-computer >/dev/null 2>&1; then
  if audit_json=$(hey-computer --socket "$SOCKET" server audit --limit 50 --json 2>/dev/null); then
    if printf '%s' "$audit_json" | jq -e 'type == "array"' >/dev/null 2>&1; then
      pass "SEC-4: Server audit log queryable via local socket"
    else
      warn "SEC-4: Unexpected audit JSON format"
    fi
  else
    warn "SEC-4: Could not query server audit log (daemon may be starting)"
  fi
else
  warn "SEC-4: Daemon socket ${SOCKET} not present yet"
fi

# ---------------------------------------------------------------------------
# SEC-5: Non-Root Services, NoNewPrivileges & Deny List
# ---------------------------------------------------------------------------
echo "--- SEC-5: Service Hardening & Permissions Deny ---"

for unit in hey-computer.service hey-computer-messenger-bridge.service hey-computer-obsidian-sync.service hc-sandbox-runner.service nb-gitlab-ssh-proxy.service gemini-key-proxy.service; do
  if ! systemctl cat "$unit" >/dev/null 2>&1; then
    warn "SEC-5: Unit $unit not installed"
    continue
  fi
  nnp=$(systemctl show "$unit" -p NoNewPrivileges --value 2>/dev/null || true)
  psys=$(systemctl show "$unit" -p ProtectSystem --value 2>/dev/null || true)
  usr=$(systemctl show "$unit" -p User --value 2>/dev/null || true)
  dyn=$(systemctl show "$unit" -p DynamicUser --value 2>/dev/null || true)
  if [ "$nnp" = "yes" ] && [ "$psys" = "strict" ] && { [ "$dyn" = "yes" ] || { [ -n "$usr" ] && [ "$usr" != "root" ]; }; }; then
    pass "SEC-5: $unit runs non-root (User=${usr:-dynamic}, NoNewPrivileges=yes, ProtectSystem=strict)"
  else
    fail "SEC-5: $unit hardening incomplete (User=${usr}, DynamicUser=${dyn}, NoNewPrivileges=${nnp}, ProtectSystem=${psys})"
  fi
done

if [ -n "$HC_CONFIG" ] && grep -q 'nixos-rebuild' "$HC_CONFIG" && grep -q '"sudo"' "$HC_CONFIG"; then
  pass "SEC-5: permissions.deny includes sudo and nixos-rebuild"
else
  fail "SEC-5: permissions.deny missing expected privileged commands"
fi

# ---------------------------------------------------------------------------
# SEC-6: NetBird GitLab-Only Containment & Zero Grafana on brainix
# ---------------------------------------------------------------------------
echo "--- SEC-6: NetBird GitLab-Only Containment ---"

if ip route | grep -qE '\bwt0\b|100\.64\.|100\.(6[4-9]|[7-9][0-9]|1[0-1][0-9]|12[0-7])\.'; then
  fail "SEC-6: Host routing table contains NetBird/CGNAT route (must stay isolated in containers.nb-gitlab)"
else
  pass "SEC-6: Host routing table has zero NetBird routes"
fi

if [ -n "$HC_CONFIG" ] && grep -qi 'grafana' "$HC_CONFIG"; then
  # Ensure grafana only appears in instructions prose, never as an [mcp.grafana] table.
  if grep -qE '^\[mcp\.["'\'']?grafana["'\'']?\]' "$HC_CONFIG"; then
    fail "SEC-6: [mcp.grafana] found in brainix config.toml (must be delegated to worknix)"
  else
    pass "SEC-6: Zero [mcp.grafana] server configured on brainix"
  fi
else
  pass "SEC-6: Zero [mcp.grafana] server configured on brainix"
fi

if curl -sS --max-time 5 --resolve grafana.tools.meetovo.dev:443:10.233.1.2 https://grafana.tools.meetovo.dev/ >/dev/null 2>&1; then
  fail "SEC-6: SNI proxy allowed grafana.tools.meetovo.dev (must fail closed!)"
else
  pass "SEC-6: SNI proxy fails closed for grafana.tools.meetovo.dev"
fi

if curl -sS --max-time 5 --resolve dex.tools.meetovo.dev:443:10.233.1.2 https://dex.tools.meetovo.dev/ >/dev/null 2>&1; then
  fail "SEC-6: SNI proxy allowed dex.tools.meetovo.dev (must fail closed!)"
else
  pass "SEC-6: SNI proxy fails closed for dex.tools.meetovo.dev"
fi

# ---------------------------------------------------------------------------
# SEC-7: Coding Sandbox Isolation (hc-sandbox user & cgroups v2 slice)
# ---------------------------------------------------------------------------
echo "--- SEC-7: Coding Sandbox Isolation ---"

sb_user=$(systemctl show hc-sandbox-runner.service -p User --value 2>/dev/null || true)
sb_slice=$(systemctl show hc-sandbox-runner.service -p Slice --value 2>/dev/null || true)
sb_inacc=$(systemctl show hc-sandbox-runner.service -p InaccessiblePaths --value 2>/dev/null || true)
if [ "$sb_user" = "hc-sandbox" ] && [ "$sb_slice" = "hc-sandbox.slice" ] && printf '%s' "$sb_inacc" | grep -q '/var/lib/hey-computer/state'; then
  pass "SEC-7: hc-sandbox-runner runs as hc-sandbox in hc-sandbox.slice with InaccessiblePaths isolating server state"
else
  fail "SEC-7: hc-sandbox-runner isolation mismatch (User=${sb_user}, Slice=${sb_slice})"
fi

if sudo -u hc-sandbox test -r /var/lib/hey-computer/state 2>/dev/null || sudo -u hc-sandbox test -r /var/lib/hey-computer/vault 2>/dev/null; then
  fail "SEC-7: hc-sandbox user can read /var/lib/hey-computer/{state,vault}"
else
  pass "SEC-7: hc-sandbox user cannot read /var/lib/hey-computer/{state,vault}"
fi

mem_max=$(systemctl show hc-sandbox.slice -p MemoryMax --value 2>/dev/null || true)
tasks_max=$(systemctl show hc-sandbox.slice -p TasksMax --value 2>/dev/null || true)
if [ -n "$mem_max" ] && [ "$mem_max" != "infinity" ] && [ -n "$tasks_max" ] && [ "$tasks_max" != "infinity" ]; then
  pass "SEC-7: hc-sandbox.slice enforces cgroups v2 caps (MemoryMax=${mem_max}, TasksMax=${tasks_max})"
else
  fail "SEC-7: hc-sandbox.slice missing MemoryMax or TasksMax cap"
fi

if [ -n "$HC_CONFIG" ] && grep -q 'vpn_gitlab_proxy_socket = "/run/nb-gitlab/ssh.sock"' "$HC_CONFIG"; then
  pass "SEC-7: config.toml points vpn_gitlab_proxy_socket at /run/nb-gitlab/ssh.sock"
else
  fail "SEC-7: config.toml missing vpn_gitlab_proxy_socket = \"/run/nb-gitlab/ssh.sock\""
fi

if [ -S /run/nb-gitlab/ssh.sock ]; then
  proxy_meta=$(stat -c '%a %G' /run/nb-gitlab/ssh.sock)
  if [ "$proxy_meta" = "660 hc-sandbox" ]; then
    pass "SEC-7: /run/nb-gitlab/ssh.sock is mode 0660 group hc-sandbox"
  else
    fail "SEC-7: /run/nb-gitlab/ssh.sock has unexpected mode/group (${proxy_meta})"
  fi
else
  warn "SEC-7: /run/nb-gitlab/ssh.sock not listening yet (nb-gitlab-ssh-proxy.service)"
fi

# ---------------------------------------------------------------------------
# SEC-8: OAuth vs API-Key Separation & Secret Ownership
# ---------------------------------------------------------------------------
echo "--- SEC-8: OAuth vs API-Key Separation ---"

if [ -f /run/agenix/gemini-api-key ]; then
  g_meta=$(stat -c '%a %U:%G' /run/agenix/gemini-api-key)
  if [ "$g_meta" = "400 root:root" ] && ! sudo -u hey-computer test -r /run/agenix/gemini-api-key 2>/dev/null; then
    pass "SEC-8: /run/agenix/gemini-api-key is 0400 root:root and unreadable by hey-computer"
  else
    fail "SEC-8: /run/agenix/gemini-api-key unsafe permissions/access (${g_meta})"
  fi
else
  warn "SEC-8: /run/agenix/gemini-api-key not present"
fi

if [ -f /run/agenix/brainix-keyring-password ]; then
  k_meta=$(stat -c '%a %U:%G' /run/agenix/brainix-keyring-password)
  if [ "$k_meta" = "400 root:root" ] && ! sudo -u hey-computer test -r /run/agenix/brainix-keyring-password 2>/dev/null; then
    pass "SEC-8: /run/agenix/brainix-keyring-password is 0400 root:root and unreadable by hey-computer"
  else
    fail "SEC-8: /run/agenix/brainix-keyring-password unsafe permissions/access (${k_meta})"
  fi
else
  warn "SEC-8: /run/agenix/brainix-keyring-password not created yet (pending M3b agenix -e)"
fi

proxy_origin_code=$(curl -sS --max-time 5 -o /dev/null -w '%{http_code}' -H 'Origin: https://evil.example' 'http://127.0.0.1:8765/v1beta/models' 2>/dev/null || echo "000")
if [ "$proxy_origin_code" = "403" ]; then
  pass "SEC-8: gemini-key-proxy rejects browser Origin header (HTTP 403)"
else
  warn "SEC-8: gemini-key-proxy Origin probe returned HTTP ${proxy_origin_code} (expected 403)"
fi

# ---------------------------------------------------------------------------
# SEC-9: Strictly Read-Only Messenger Bridge & Zero Signal Desktop Import
# ---------------------------------------------------------------------------
echo "--- SEC-9: Read-Only Messenger Bridge ---"

if [ -n "$BRIDGE_CONFIG" ] && grep -qx 'read_only = true' "$BRIDGE_CONFIG" && grep -qx 'desktop_dir = ""' "$BRIDGE_CONFIG"; then
  pass "SEC-9: bridge.toml enforces read_only = true and desktop_dir = \"\""
else
  fail "SEC-9: bridge.toml missing read_only = true or desktop_dir = \"\" (${BRIDGE_CONFIG:-missing})"
fi

if [ -f /etc/hey-computer/bridge.toml ]; then
  etc_br_mode=$(stat -L -c '%a' /etc/hey-computer/bridge.toml)
  if [ "$etc_br_mode" = "444" ] && grep -qx 'read_only = true' /etc/hey-computer/bridge.toml; then
    pass "SEC-9: /etc/hey-computer/bridge.toml is mode 0444 with read_only = true"
  else
    fail "SEC-9: /etc/hey-computer/bridge.toml failed mode/read_only check (mode=${etc_br_mode})"
  fi
else
  fail "SEC-9: /etc/hey-computer/bridge.toml missing"
fi

br_inacc=$(systemctl show hey-computer-messenger-bridge.service -p InaccessiblePaths --value 2>/dev/null || true)
if printf '%s' "$br_inacc" | grep -q '/var/lib/hey-computer/state'; then
  pass "SEC-9: hey-computer-messenger-bridge isolates /var/lib/hey-computer/state via InaccessiblePaths"
else
  fail "SEC-9: hey-computer-messenger-bridge missing InaccessiblePaths=/var/lib/hey-computer/state"
fi

# ---------------------------------------------------------------------------
# SEC-10: Zero Secrets in /nix/store & Strict State Dir Permissions
# ---------------------------------------------------------------------------
echo "--- SEC-10: Zero Secrets in /nix/store & Directory Hygiene ---"

secret_hits=0
for cfg_file in "$HC_CONFIG" "$BRIDGE_CONFIG" "$NGINX_CONFIG"; do
  [ -n "$cfg_file" ] && [ -f "$cfg_file" ] || continue
  if grep -qE 'AIza[0-9A-Za-z_-]{20,}|xox[a-z]-[0-9A-Za-z-]{10,}|glpat-[0-9A-Za-z_-]{10,}|sk-ant-[0-9A-Za-z_-]{10,}|BEGIN (RSA |EC |OPENSSH |)PRIVATE KEY' "$cfg_file"; then
    fail "SEC-10: Secret pattern detected in store file $cfg_file"
    secret_hits=1
  fi
done
if [ "$secret_hits" -eq 0 ]; then
  pass "SEC-10: Zero secret patterns in generated /nix/store configs"
fi

for priv_dir in /var/lib/hey-computer /var/lib/hey-computer/state /var/lib/hey-computer/bridge /var/lib/hey-computer/vault /var/lib/hc-sandboxes; do
  if [ -d "$priv_dir" ]; then
    dmode=$(stat -c '%a' "$priv_dir")
    if [ "$dmode" = "700" ]; then
      pass "SEC-10: $priv_dir is strictly mode 0700"
    else
      fail "SEC-10: $priv_dir mode is ${dmode} (expected 0700)"
    fi
  else
    warn "SEC-10: $priv_dir does not exist yet"
  fi
done

echo ""
echo "=== Summary: PASS=${PASS} WARN=${WARN} FAIL=${FAIL} ==="
if [ "$FAIL" -gt 0 ]; then
  exit 1
fi
exit 0
