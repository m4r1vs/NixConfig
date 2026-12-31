import argparse
import json
import os
import re
import shlex
import subprocess
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

DEFAULT_HOST = os.environ.get("NIXNER_SSH_HOST", "nixner")
DEFAULT_TIMEOUT = 25.0
UNIT_RE = re.compile(r"^[A-Za-z0-9@._:-]+$")
CORE_UNITS = (
    "nginx.service",
    "bind.service",
    "postgresql.service",
    "comin.service",
    "fail2ban.service",
    "sshd.service",
    "site-homepage.service",
    "site-josis-art.service",
    "site-terratracker.service",
)
SITES = (
    ("homepage", "marius.niveri.dev"),
    ("josis-art", "josis.art"),
    ("terratracker", "terratracker.niveri.dev"),
    ("ccc-stremio", "ccc-stremio.niveri.dev"),
    ("stremio-watchlist", "watchlist.niveri.dev"),
)


def ssh_bin() -> str:
    return os.environ.get("NIXNER_SSH_BIN", "ssh")


def control_socket_path() -> Optional[str]:
    if os.environ.get("NIXNER_NO_CONTROLMASTER", "").lower() in ("1", "true", "yes"):
        return None
    runtime_dir = os.environ.get("XDG_RUNTIME_DIR")
    if not runtime_dir:
        return None
    sock_dir = Path(runtime_dir) / "nixner-ctl"
    try:
        sock_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
        os.chmod(sock_dir, 0o700)
    except OSError:
        return None
    path = str(sock_dir / "cm")
    return path if len(path) < 95 else None


def build_ssh_cmd(host: str, remote_cmd: str, connect_timeout: int = 8) -> List[str]:
    cmd = [
        ssh_bin(),
        "-n",
        "-o",
        "BatchMode=yes",
        "-o",
        f"ConnectTimeout={connect_timeout}",
        "-o",
        "ServerAliveInterval=5",
        "-o",
        "ServerAliveCountMax=2",
    ]
    cm_path = control_socket_path()
    if cm_path:
        cmd.extend(
            [
                "-o",
                "ControlMaster=auto",
                "-o",
                "ControlPersist=120",
                "-o",
                f"ControlPath={cm_path}",
            ]
        )
    cmd.extend([host, remote_cmd])
    return cmd


def run_ssh(host: str, remote_cmd: str, timeout: float = DEFAULT_TIMEOUT) -> Tuple[int, str, str]:
    cmd = build_ssh_cmd(host, remote_cmd)
    try:
        proc = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
        return proc.returncode, proc.stdout, proc.stderr
    except subprocess.TimeoutExpired as exc:
        raise RuntimeError(
            f"SSH to '{host}' timed out after {int(timeout)}s — "
            "if 1Password SSH agent prompted for approval or is locked, unlock/approve 1Password and retry."
        ) from exc
    except OSError as exc:
        raise RuntimeError(f"failed to execute ssh: {exc}") from exc


def require_ssh(host: str, remote_cmd: str, timeout: float = DEFAULT_TIMEOUT) -> str:
    rc, out, err = run_ssh(host, remote_cmd, timeout=timeout)
    if rc != 0:
        detail = (err or out or f"exit status {rc}").strip()
        if "Permission denied" in detail or "agent refused" in detail:
            detail += " (check that 1Password SSH agent is unlocked and approved)"
        raise RuntimeError(f"ssh {host} failed: {detail}")
    return out


def validate_unit(unit: str) -> str:
    cleaned = unit.strip()
    if not cleaned or not UNIT_RE.fullmatch(cleaned):
        raise RuntimeError(f"invalid systemd unit name: {unit!r}")
    return cleaned


def _split_sections(raw: str) -> Dict[str, str]:
    sections: Dict[str, str] = {}
    current_key: Optional[str] = None
    buf: List[str] = []
    for line in raw.splitlines():
        if line.startswith("=== ") and line.endswith(" ==="):
            if current_key is not None:
                sections[current_key] = "\n".join(buf).strip()
            current_key = line[4:-4].strip()
            buf = []
        elif current_key is not None:
            buf.append(line)
    if current_key is not None:
        sections[current_key] = "\n".join(buf).strip()
    return sections


def parse_comin_summary(comin_raw: str) -> Dict[str, Any]:
    if not comin_raw:
        return {"available": False}
    try:
        data = json.loads(comin_raw)
    except ValueError:
        return {"available": False, "parse_error": "invalid comin JSON"}
    if not isinstance(data, dict):
        return {"available": False}

    builder = data.get("builder") if isinstance(data.get("builder"), dict) else {}
    deployer = data.get("deployer") if isinstance(data.get("deployer"), dict) else {}
    fetcher = data.get("fetcher") if isinstance(data.get("fetcher"), dict) else {}
    b_gen = builder.get("generation") if isinstance(builder.get("generation"), dict) else {}
    dep = deployer.get("deployment") if isinstance(deployer.get("deployment"), dict) else {}
    d_gen = dep.get("generation") if isinstance(dep.get("generation"), dict) else {}

    def _git_sha(gen: Dict[str, Any]) -> str:
        src = gen.get("source") if isinstance(gen.get("source"), dict) else {}
        git = src.get("git") if isinstance(src.get("git"), dict) else {}
        return str(git.get("selected_commit_id") or "")

    remotes = (
        fetcher.get("git_repository_status", {}).get("remotes", [])
        if isinstance(fetcher.get("git_repository_status"), dict)
        else []
    )
    fetch_errors = [
        str(r.get("fetch_error_msg"))
        for r in remotes
        if isinstance(r, dict) and r.get("fetch_error_msg")
    ]

    return {
        "available": True,
        "busy": bool(
            builder.get("is_evaluating")
            or builder.get("is_building")
            or deployer.get("is_deploying")
        ),
        "is_evaluating": bool(builder.get("is_evaluating")),
        "is_building": bool(builder.get("is_building")),
        "is_deploying": bool(deployer.get("is_deploying")),
        "build_commit": _git_sha(b_gen),
        "deployed_commit": _git_sha(d_gen),
        "deployment_status": dep.get("status") or "",
        "eval_err": b_gen.get("eval_err") or "",
        "build_err": b_gen.get("build_err") or "",
        "deploy_err": dep.get("error_msg") or "",
        "fetch_errors": fetch_errors,
    }


def parse_status_output(raw: str) -> Dict[str, Any]:
    sec = _split_sections(raw)
    unit_states: Dict[str, str] = {}
    for line in sec.get("UNITS", "").splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            unit_states[k.strip()] = v.strip()

    failed_units = [
        line.split()[0]
        for line in sec.get("FAILED", "").splitlines()
        if line.strip()
    ]

    boot_lines = sec.get("BOOT", "").splitlines()
    boot_map: Dict[str, str] = {}
    for line in boot_lines:
        if "=" in line:
            k, v = line.split("=", 1)
            boot_map[k.strip()] = v.strip()

    reboot_needed = (
        boot_map.get("booted_kernel", "") != boot_map.get("current_kernel", "")
        or boot_map.get("booted_initrd", "") != boot_map.get("current_initrd", "")
    )
    comin = parse_comin_summary(sec.get("COMIN", ""))

    return {
        "host": sec.get("HOST", ""),
        "uptime": sec.get("UPTIME", ""),
        "kernel": sec.get("KERNEL", ""),
        "reboot_needed": reboot_needed,
        "memory": sec.get("MEMORY", ""),
        "disk": sec.get("DISK", ""),
        "failed_units": failed_units,
        "units": unit_states,
        "comin": comin,
    }


STATUS_REMOTE_SCRIPT = """
echo "=== HOST ==="
hostname -f 2>/dev/null || hostname
echo "=== UPTIME ==="
uptime
echo "=== KERNEL ==="
uname -r
echo "=== BOOT ==="
echo "booted_kernel=$(readlink -f /run/booted-system/kernel 2>/dev/null || true)"
echo "current_kernel=$(readlink -f /run/current-system/kernel 2>/dev/null || true)"
echo "booted_initrd=$(readlink -f /run/booted-system/initrd 2>/dev/null || true)"
echo "current_initrd=$(readlink -f /run/current-system/initrd 2>/dev/null || true)"
echo "=== MEMORY ==="
free -h
echo "=== DISK ==="
df -hP / /boot
echo "=== FAILED ==="
systemctl --failed --no-legend --plain 2>/dev/null || true
echo "=== UNITS ==="
for u in """ + " ".join(CORE_UNITS) + """; do
  printf '%s=%s\\n' "$u" "$(systemctl is-active "$u" 2>/dev/null || true)"
done
echo "=== COMIN ==="
comin status --json 2>/dev/null || true
"""


def cmd_status(args: argparse.Namespace) -> int:
    raw = require_ssh(args.host, STATUS_REMOTE_SCRIPT, timeout=args.timeout)
    parsed = parse_status_output(raw)
    if args.json:
        print(json.dumps(parsed, ensure_ascii=False, indent=2))
        return 0

    print(f"nixner Health Summary ({parsed['host'] or args.host})")
    print(f"  Uptime:  {parsed['uptime']}")
    reboot_s = "YES (pending nightly 04:30 auto-reboot)" if parsed["reboot_needed"] else "no"
    print(f"  Kernel:  {parsed['kernel']} | Reboot pending: {reboot_s}")
    if parsed["failed_units"]:
        print(f"  FAILED:  {', '.join(parsed['failed_units'])}")
    else:
        print("  Failed:  none")

    unhealthy = [f"{u}={st}" for u, st in parsed["units"].items() if st != "active"]
    if unhealthy:
        print(f"  Core units (non-active): {', '.join(unhealthy)}")
    else:
        print(f"  Core units: all {len(parsed['units'])} active")

    c = parsed["comin"]
    if c.get("available"):
        sha = (c.get("deployed_commit") or c.get("build_commit") or "unknown")[:10]
        state = "busy" if c.get("busy") else (c.get("deployment_status") or "idle")
        errs = [
            f"{k}: {v}"
            for k, v in (
                ("eval", c.get("eval_err")),
                ("build", c.get("build_err")),
                ("deploy", c.get("deploy_err")),
            )
            if v
        ]
        if c.get("fetch_errors"):
            errs.append("fetch: " + "; ".join(c["fetch_errors"]))
        err_part = f" | ERRORS: {'; '.join(errs)}" if errs else ""
        print(f"  comin:   status={state}, commit={sha}{err_part}")
    else:
        print("  comin:   status unavailable")

    if parsed["memory"]:
        print("\nMemory:")
        for line in parsed["memory"].splitlines():
            print(f"  {line}")
    if parsed["disk"]:
        print("\nDisk:")
        for line in parsed["disk"].splitlines():
            print(f"  {line}")
    return 0


def cmd_comin(args: argparse.Namespace) -> int:
    remote = (
        'echo "=== COMIN ==="\n'
        'comin status --json 2>/dev/null || true\n'
        'echo "=== LOGS ==="\n'
        f'journalctl -u comin -n {int(args.lines)} --no-pager --output=short-iso 2>/dev/null || true\n'
    )
    raw = require_ssh(args.host, remote, timeout=args.timeout)
    sec = _split_sections(raw)
    summary = parse_comin_summary(sec.get("COMIN", ""))
    logs = sec.get("LOGS", "")

    if args.json:
        raw_comin = None
        if sec.get("COMIN"):
            try:
                raw_comin = json.loads(sec["COMIN"])
            except ValueError:
                raw_comin = None
        print(
            json.dumps(
                {"summary": summary, "raw": raw_comin, "logs": logs.splitlines()},
                ensure_ascii=False,
                indent=2,
            )
        )
        return 0

    print(f"comin GitOps Status ({args.host})")
    print(f"  Status:          {summary.get('deployment_status') or 'unknown'} (busy={summary.get('busy')})")
    print(f"  Deployed commit: {summary.get('deployed_commit') or 'unknown'}")
    print(f"  Build commit:    {summary.get('build_commit') or 'unknown'}")
    for key, label in (("eval_err", "Eval error"), ("build_err", "Build error"), ("deploy_err", "Deploy error")):
        if summary.get(key):
            print(f"  {label}: {summary[key]}")
    if summary.get("fetch_errors"):
        print(f"  Fetch errors:    {'; '.join(summary['fetch_errors'])}")
    if logs:
        print(f"\nRecent comin logs (last {args.lines}):")
        print(logs)
    return 0


def cmd_logs(args: argparse.Namespace) -> int:
    unit = validate_unit(args.unit)
    parts = [
        "journalctl",
        "-u",
        shlex.quote(unit),
        "-n",
        str(int(args.lines)),
        "--no-pager",
        "--output=short-iso",
    ]
    if args.since:
        parts.extend(["--since", shlex.quote(args.since)])
    if args.priority:
        parts.extend(["-p", shlex.quote(args.priority)])
    out = require_ssh(args.host, " ".join(parts), timeout=args.timeout)
    print(out, end="" if out.endswith("\n") else "\n")
    return 0


def cmd_sites(args: argparse.Namespace) -> int:
    site_names = " ".join(name for name, _ in SITES)
    remote = f"""
for s in {site_names}; do
  echo "=== SITE:$s ==="
  unit="site-$s.service"
  printf 'active=%s\\n' "$(systemctl is-active "$unit" 2>/dev/null || true)"
  printf 'sub=%s\\n' "$(systemctl show "$unit" -p SubState --value 2>/dev/null || true)"
  printf 'restarts=%s\\n' "$(systemctl show "$unit" -p NRestarts --value 2>/dev/null || true)"
  printf 'since=%s\\n' "$(systemctl show "$unit" -p ActiveEnterTimestamp --value 2>/dev/null || true)"
  printf 'target=%s\\n' "$(readlink -f "/nix/var/nix/profiles/sites/$s" 2>/dev/null || true)"
  printf 'socket=%s\\n' "$([ -S "/run/site-$s/server.sock" ] && echo present || echo missing)"
done
"""
    raw = require_ssh(args.host, remote, timeout=args.timeout)
    sec = _split_sections(raw)
    domain_map = dict(SITES)
    results: List[Dict[str, Any]] = []
    for name, domain in SITES:
        block = sec.get(f"SITE:{name}", "")
        kv: Dict[str, str] = {}
        for line in block.splitlines():
            if "=" in line:
                k, v = line.split("=", 1)
                kv[k.strip()] = v.strip()
        results.append(
            {
                "name": name,
                "domain": domain_map[name],
                "unit": f"site-{name}.service",
                "active": kv.get("active", "unknown"),
                "sub": kv.get("sub", ""),
                "restarts": kv.get("restarts", "0"),
                "since": kv.get("since", ""),
                "target": kv.get("target", ""),
                "socket": kv.get("socket", "unknown"),
            }
        )

    if args.json:
        print(json.dumps({"host": args.host, "sites": results}, ensure_ascii=False, indent=2))
        return 0

    print(f"Push-Deployed Sites on {args.host}:")
    for s in results:
        print(
            f"  - {s['name']} ({s['domain']}): {s['active']} ({s['sub']}), "
            f"restarts={s['restarts']}, socket={s['socket']}"
        )
        if s["since"]:
            print(f"      active since: {s['since']}")
        if s["target"]:
            print(f"      store path:   {s['target']}")
    return 0


def cmd_backups(args: argparse.Namespace) -> int:
    remote = """
echo "=== SERVICE ==="
systemctl show postgresqlBackup-terratracker.service postgresqlBackup-watchlist.service -p Id -p ActiveState -p Result -p ExecMainStatus -p ExecMainExitTimestamp --no-pager 2>/dev/null || true
echo "=== TIMER ==="
systemctl show postgresqlBackup-terratracker.timer postgresqlBackup-watchlist.timer -p Id -p ActiveState -p NextElapseUSecRealtime --no-pager 2>/dev/null || true
echo "=== FILES ==="
ls -lh --time-style=long-iso /var/backup/postgresql/ 2>/dev/null || echo "(no local backup files or unreadable)"
"""
    raw = require_ssh(args.host, remote, timeout=args.timeout)
    sec = _split_sections(raw)
    if args.json:
        print(json.dumps({"host": args.host, "sections": sec}, ensure_ascii=False, indent=2))
        return 0

    print(f"PostgreSQL Backups on {args.host} (GCS bucket: gs://nixner-postgres-backups/)")
    for title, key in (("Service", "SERVICE"), ("Timer", "TIMER"), ("Local Files", "FILES")):
        print(f"\n{title}:")
        for line in sec.get(key, "").splitlines():
            print(f"  {line}")
    return 0


def cmd_dns(args: argparse.Namespace) -> int:
    remote = """
echo "=== BIND ==="
systemctl is-active bind.service 2>/dev/null || true
echo "=== ZONES ==="
for z in niveri.dev niveri.de josis.art; do
  if command -v dig >/dev/null 2>&1; then
    printf '%s: %s\\n' "$z" "$(dig @127.0.0.1 +short +time=2 +tries=1 SOA "$z" 2>/dev/null || echo failed)"
  else
    printf '%s: (dig not installed on server)\\n' "$z"
  fi
done
"""
    raw = require_ssh(args.host, remote, timeout=args.timeout)
    sec = _split_sections(raw)
    if args.json:
        print(json.dumps({"host": args.host, "bind": sec.get("BIND", ""), "zones": sec.get("ZONES", "").splitlines()}, ensure_ascii=False, indent=2))
        return 0

    print(f"Authoritative BIND DNS on {args.host}: bind.service={sec.get('BIND', 'unknown')}")
    for line in sec.get("ZONES", "").splitlines():
        print(f"  {line}")
    return 0


def build_parser() -> argparse.ArgumentParser:
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument("--host", default=DEFAULT_HOST, help="SSH host alias (default: nixner)")
    common.add_argument("--timeout", type=float, default=DEFAULT_TIMEOUT, help="SSH command timeout in seconds")

    p = argparse.ArgumentParser(
        prog="nixner-ctl",
        description="Read-only operational diagnostics for the remote nixner GCP NixOS server over ssh",
    )
    sub = p.add_subparsers(dest="cmd", required=True)

    p_status = sub.add_parser("status", parents=[common], help="Batched host, systemd, disk, RAM, and comin health summary")
    p_status.add_argument("--json", action="store_true", help="Output structured JSON")
    p_status.set_defaults(func=cmd_status)

    p_comin = sub.add_parser("comin", parents=[common], help="Inspect comin GitOps status and recent journal logs")
    p_comin.add_argument("-n", "--lines", type=int, default=40, help="Number of recent journal lines (default: 40)")
    p_comin.add_argument("--json", action="store_true", help="Output structured JSON")
    p_comin.set_defaults(func=cmd_comin)

    p_logs = sub.add_parser("logs", parents=[common], help="Read journalctl logs for a systemd unit")
    p_logs.add_argument("unit", help="Systemd unit name (e.g. comin, nginx, site-terratracker, postgresql, bind)")
    p_logs.add_argument("-n", "--lines", type=int, default=60, help="Number of journal lines (default: 60)")
    p_logs.add_argument("--since", default=None, help="journalctl --since value (e.g. '1 hour ago')")
    p_logs.add_argument("-p", "--priority", default=None, help="journalctl priority filter (e.g. warning, err)")
    p_logs.set_defaults(func=cmd_logs)

    p_sites = sub.add_parser("sites", parents=[common], help="Inspect push-deployed Bun/SvelteKit sites and sockets")
    p_sites.add_argument("--json", action="store_true", help="Output structured JSON")
    p_sites.set_defaults(func=cmd_sites)

    p_backups = sub.add_parser("backups", parents=[common], help="Inspect PostgreSQL backup service, timer, and files")
    p_backups.add_argument("--json", action="store_true", help="Output structured JSON")
    p_backups.set_defaults(func=cmd_backups)

    p_dns = sub.add_parser("dns", parents=[common], help="Inspect BIND DNS service and authoritative zone SOAs")
    p_dns.add_argument("--json", action="store_true", help="Output structured JSON")
    p_dns.set_defaults(func=cmd_dns)

    return p


def main(argv: Optional[List[str]] = None) -> int:
    args = build_parser().parse_args(argv)
    try:
        return args.func(args)
    except RuntimeError as exc:
        print(f"nixner-ctl: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
