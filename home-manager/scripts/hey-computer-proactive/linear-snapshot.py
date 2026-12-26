import argparse
import datetime as dt
import json
import os
import sqlite3
import sys
import tempfile
import urllib.parse
from zoneinfo import ZoneInfo

TZ = ZoneInfo(os.environ.get("LINEAR_SNAPSHOT_TZ", os.environ.get("TZ", "Europe/Berlin")))
RETENTION_DAYS = 21
DONE_STATES = {"done", "completed", "canceled", "cancelled", "duplicate"}
QUIET_STALE_DAYS = 7


def _write_json_atomic(path: str, payload: dict) -> None:
    parent = os.path.dirname(os.path.abspath(path)) or "."
    os.makedirs(parent, mode=0o700, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".tmp-linear-", dir=parent)
    try:
        os.chmod(tmp, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(payload, fh, ensure_ascii=False, indent=2)
            fh.write("\n")
        os.replace(tmp, path)
    except Exception:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def _completed_brief_dates(history_db: str | None, target_date: str) -> set[str] | None:
    """Return dates strictly before target_date that have a completed Morning Brief."""
    if not history_db or not os.path.isfile(history_db):
        return None
    try:
        uri = f"file:{urllib.parse.quote(os.path.abspath(history_db))}?mode=ro"
        conn = sqlite3.connect(uri, uri=True, timeout=3.0)
        rows = conn.execute(
            """
            SELECT t.created_at
            FROM turns t
            LEFT JOIN schedules s ON t.schedule_id = s.id
            WHERE t.status = 'completed'
              AND length(trim(t.answer)) > 0
              AND (s.name = 'morning-digest' OR t.answer LIKE '# Morning Brief%')
            ORDER BY t.created_at DESC
            LIMIT 45
            """
        ).fetchall()
        conn.close()
    except Exception:
        return None

    dates = set()
    for (created_ms,) in rows:
        ms = int(created_ms or 0)
        if ms <= 0:
            continue
        d = dt.datetime.fromtimestamp(ms / 1000.0, tz=TZ).date().isoformat()
        if d < target_date:
            dates.add(d)
    return dates


def _normalize_issue(raw: dict) -> dict | None:
    if not isinstance(raw, dict):
        return None
    ident = str(raw.get("identifier") or raw.get("id") or "").strip()
    if not ident:
        return None
    title = str(raw.get("title") or "").strip()
    state = raw.get("state")
    if isinstance(state, dict):
        state = state.get("name") or state.get("type") or ""
    state_str = str(state or "").strip()
    prio = raw.get("priority")
    if isinstance(prio, dict):
        prio = prio.get("name") or prio.get("value") or ""
    prio_str = str(prio or "").strip()
    project = raw.get("project")
    if isinstance(project, dict):
        project = project.get("name") or ""
    project_str = str(project or "").strip()
    labels_raw = raw.get("labels") or []
    labels = []
    if isinstance(labels_raw, list):
        for lb in labels_raw:
            name = lb.get("name") if isinstance(lb, dict) else str(lb)
            name = str(name or "").strip()
            if name:
                labels.append(name)
    return {
        "id": ident,
        "title": title,
        "url": str(raw.get("url") or "").strip(),
        "state": state_str,
        "priority": prio_str,
        "project": project_str,
        "due": str(raw.get("due") or raw.get("dueDate") or raw.get("due_date") or "").strip(),
        "updated_at": str(raw.get("updated_at") or raw.get("updatedAt") or "").strip(),
        "last_actor": str(raw.get("last_actor") or raw.get("lastActor") or "").strip(),
        "last_actor_is_self": bool(raw.get("last_actor_is_self") or raw.get("lastActorIsSelf") or False),
        "last_actor_is_bot": bool(raw.get("last_actor_is_bot") or raw.get("lastActorIsBot") or False),
        "note": str(raw.get("note") or raw.get("summary") or "").strip(),
        "labels": sorted(set(labels)),
    }


def _find_baseline_snapshot(snap_dir: str, target_date: str, history_db: str | None) -> tuple[str | None, dict | None]:
    if not os.path.isdir(snap_dir):
        return None, None
    completed_dates = _completed_brief_dates(history_db, target_date)
    candidates = []
    for fname in sorted(os.listdir(snap_dir), reverse=True):
        if not fname.endswith(".json") or len(fname) != 15:
            continue
        fdate = fname[:-5]
        if fdate >= target_date:
            continue
        try:
            dt.date.fromisoformat(fdate)
        except ValueError:
            continue
        candidates.append((fdate, os.path.join(snap_dir, fname)))

    # Prefer the most recent workday snapshot that actually had a completed Morning Brief
    if completed_dates:
        for fdate, fpath in candidates:
            if fdate in completed_dates:
                try:
                    with open(fpath, "r", encoding="utf-8") as fh:
                        return fdate, json.load(fh)
                except Exception:
                    continue

    # Fallback when history.db has no matching turn (e.g. first migration / tests)
    for fdate, fpath in candidates:
        try:
            with open(fpath, "r", encoding="utf-8") as fh:
                return fdate, json.load(fh)
        except Exception:
            continue
    return None, None


def _prune_old_snapshots(snap_dir: str, target_date: str) -> None:
    if not os.path.isdir(snap_dir):
        return
    cutoff = (dt.date.fromisoformat(target_date) - dt.timedelta(days=RETENTION_DAYS)).isoformat()
    for fname in os.listdir(snap_dir):
        if not fname.endswith(".json") or len(fname) != 15:
            continue
        fdate = fname[:-5]
        if fdate < cutoff:
            try:
                os.unlink(os.path.join(snap_dir, fname))
            except OSError:
                pass


def _is_done_state(state: str) -> bool:
    return (state or "").strip().lower() in DONE_STATES


def _parse_iso_date(raw: str) -> dt.date | None:
    s = (raw or "").strip()
    if len(s) < 10:
        return None
    try:
        return dt.date.fromisoformat(s[:10])
    except ValueError:
        return None


def compute_diff(today_issues: list[dict], baseline: dict | None, baseline_date: str | None, target_date: str) -> dict:
    today_dt = dt.date.fromisoformat(target_date)
    today_map = {it["id"]: it for it in today_issues}

    if not baseline or not baseline_date:
        return {
            "status": "no_baseline",
            "date": target_date,
            "since": None,
            "total_open": sum(1 for it in today_issues if not _is_done_state(it["state"])),
            "newly_assigned": [],
            "state_changed": [],
            "updated_since_last": [],
            "closed_or_removed": [],
            "quiet_blockers": [],
            "unchanged_count": 0,
        }

    prev_raw = baseline.get("issues") or []
    prev_map = {}
    for p in prev_raw:
        norm = _normalize_issue(p)
        if norm:
            prev_map[norm["id"]] = norm

    newly_assigned = []
    state_changed = []
    updated_since_last = []
    closed_or_removed = []
    quiet_blockers = []
    unchanged_count = 0

    for ident, cur in today_map.items():
        prev = prev_map.get(ident)
        cur_done = _is_done_state(cur["state"])
        if prev is None:
            if cur_done:
                closed_or_removed.append({
                    "id": ident,
                    "title": cur["title"],
                    "url": cur["url"],
                    "reason": f"completed ({cur['state']})",
                    "note": cur["note"],
                })
            else:
                newly_assigned.append({
                    "id": ident,
                    "title": cur["title"],
                    "url": cur["url"],
                    "state": cur["state"],
                    "priority": cur["priority"],
                    "due": cur["due"],
                    "note": cur["note"],
                })
            continue

        prev_done = _is_done_state(prev["state"])
        issue_url = cur["url"] or prev["url"]
        if cur["state"] != prev["state"]:
            if cur_done and not prev_done:
                closed_or_removed.append({
                    "id": ident,
                    "title": cur["title"],
                    "url": issue_url,
                    "reason": f"{prev['state']} -> {cur['state']}",
                    "note": cur["note"],
                })
            else:
                state_changed.append({
                    "id": ident,
                    "title": cur["title"],
                    "url": issue_url,
                    "from": prev["state"],
                    "to": cur["state"],
                    "actor": cur["last_actor"],
                    "note": cur["note"],
                })
            continue

        if cur_done:
            continue

        # Detect meaningful external updates (drop bot-only and Marius's own edits when marked)
        updated_changed = bool(cur["updated_at"] and cur["updated_at"] != prev["updated_at"])
        due_changed = cur["due"] != prev["due"]
        prio_changed = cur["priority"] != prev["priority"]
        labels_changed = cur["labels"] != prev["labels"]
        is_noise = cur["last_actor_is_bot"] or cur["last_actor_is_self"]

        if (due_changed or prio_changed or (updated_changed and not is_noise) or (labels_changed and not is_noise)):
            changes = []
            if prio_changed:
                changes.append(f"priority {prev['priority'] or 'none'} -> {cur['priority'] or 'none'}")
            if due_changed:
                changes.append(f"due {prev['due'] or 'none'} -> {cur['due'] or 'none'}")
            if labels_changed:
                added = sorted(set(cur["labels"]) - set(prev["labels"]))
                if added:
                    changes.append("labels +" + ",".join(added))
            if updated_changed and not changes:
                changes.append("updated")
            updated_since_last.append({
                "id": ident,
                "title": cur["title"],
                "url": issue_url,
                "state": cur["state"],
                "detail": "; ".join(changes),
                "actor": cur["last_actor"],
                "note": cur["note"],
            })
            continue

        # Unchanged open ticket — check if it is a quiet timebomb (overdue, due <=2d, or stale high/urgent)
        due_dt = _parse_iso_date(cur["due"])
        upd_dt = _parse_iso_date(cur["updated_at"])
        is_high = cur["priority"].lower() in ("urgent", "high", "1", "2")
        quiet_reason = None
        if due_dt is not None and due_dt <= today_dt + dt.timedelta(days=2):
            days_left = (due_dt - today_dt).days
            if days_left < 0:
                quiet_reason = f"overdue since {cur['due']}"
            elif days_left == 0:
                quiet_reason = "due today"
            else:
                quiet_reason = f"due {cur['due']}"
        elif is_high and upd_dt is not None and (today_dt - upd_dt).days >= QUIET_STALE_DAYS:
            quiet_reason = f"{cur['priority'].lower()} priority, quiet {(today_dt - upd_dt).days}d"

        if quiet_reason:
            quiet_blockers.append({
                "id": ident,
                "title": cur["title"],
                "url": issue_url,
                "state": cur["state"],
                "reason": quiet_reason,
            })
        else:
            unchanged_count += 1

    # Tickets in baseline open set that vanished from today's list
    for ident, prev in prev_map.items():
        if ident in today_map or _is_done_state(prev["state"]):
            continue
        closed_or_removed.append({
            "id": ident,
            "title": prev["title"],
            "url": prev["url"],
            "reason": "no longer in assigned open list (closed or reassigned)",
            "note": "",
        })

    return {
        "status": "ok",
        "date": target_date,
        "since": baseline_date,
        "total_open": sum(1 for it in today_issues if not _is_done_state(it["state"])),
        "newly_assigned": newly_assigned,
        "state_changed": state_changed,
        "updated_since_last": updated_since_last,
        "closed_or_removed": closed_or_removed,
        "quiet_blockers": quiet_blockers,
        "unchanged_count": unchanged_count,
    }


def format_kv(diff: dict) -> str:
    lines = [
        f"linear_diff_status: {diff['status']}",
        f"linear_diff_since: {diff['since'] or 'none'}",
        f"linear_open_count: {diff['total_open']}",
        f"linear_unchanged_count: {diff['unchanged_count']}",
    ]
    if diff["status"] != "ok":
        return "\n".join(lines)

    def _fmt_id(it: dict) -> str:
        url = (it.get("url") or "").strip()
        if url.startswith(("http://", "https://")) and not any(c.isspace() or c in "()<>" for c in url):
            return f"[{it['id']}]({url})"
        return it["id"]

    lines.append("linear_changes:")
    any_change = False
    for it in diff["newly_assigned"]:
        any_change = True
        due = f", due {it['due']}" if it["due"] else ""
        note = f" — {it['note']}" if it["note"] else ""
        lines.append(f"- [new] {it['title']} ({_fmt_id(it)}, {it['state']}{due}){note}")
    for it in diff["state_changed"]:
        any_change = True
        who = f" by {it['actor']}" if it["actor"] else ""
        note = f" — {it['note']}" if it["note"] else ""
        lines.append(f"- [moved] {it['title']} ({_fmt_id(it)}): {it['from']} -> {it['to']}{who}{note}")
    for it in diff["updated_since_last"]:
        any_change = True
        who = f" by {it['actor']}" if it["actor"] else ""
        note = f" — {it['note']}" if it["note"] else ""
        lines.append(f"- [updated] {it['title']} ({_fmt_id(it)}, {it['state']}): {it['detail']}{who}{note}")
    for it in diff["closed_or_removed"]:
        any_change = True
        note = f" — {it['note']}" if it["note"] else ""
        lines.append(f"- [closed/removed] {it['title']} ({_fmt_id(it)}): {it['reason']}{note}")
    for it in diff["quiet_blockers"]:
        any_change = True
        lines.append(f"- [quiet_blocker] {it['title']} ({_fmt_id(it)}, {it['state']}): {it['reason']}")
    if not any_change:
        lines.append("- none (no movement since last workday brief)")
    return "\n".join(lines)


def main() -> int:
    ap = argparse.ArgumentParser(
        description="Store dated workday Linear issue snapshots and diff against the last completed Morning Brief."
    )
    ap.add_argument("mode", choices=["peek", "diff"], help="'peek' reports baseline date (0-token); 'diff' reads JSON issues on stdin, diffs, and saves snapshot.")
    ap.add_argument("--state-dir", required=True, help="Proactive state directory (stores linear-snapshots/YYYY-MM-DD.json)")
    ap.add_argument("--date", help="Target YYYY-MM-DD")
    ap.add_argument("--history-db", help="Optional hey-computer history.db to anchor baseline on completed Morning Briefs")
    ap.add_argument("--dry-run", action="store_true", help="Compute diff without writing snapshot")
    ap.add_argument("--json", action="store_true", help="Emit JSON output")
    args = ap.parse_args()

    target_date = args.date or dt.datetime.now(TZ).date().isoformat()
    dt.date.fromisoformat(target_date)
    snap_dir = os.path.join(args.state_dir, "linear-snapshots")

    baseline_date, baseline = _find_baseline_snapshot(snap_dir, target_date, args.history_db)

    if args.mode == "peek":
        payload = {
            "linear_snapshot_baseline_date": baseline_date or "none",
            "linear_snapshot_baseline_count": len((baseline or {}).get("issues") or []),
        }
        if args.json:
            print(json.dumps(payload, ensure_ascii=False, indent=2))
        else:
            print(f"linear_snapshot_baseline_date: {payload['linear_snapshot_baseline_date']}")
            print(f"linear_snapshot_baseline_count: {payload['linear_snapshot_baseline_count']}")
        return 0

    raw_in = sys.stdin.read().strip()
    if not raw_in:
        print("linear_diff_status: failed_input", file=sys.stderr)
        return 2
    try:
        parsed = json.loads(raw_in)
    except Exception as exc:
        print(f"linear_diff_status: invalid_json ({exc})", file=sys.stderr)
        return 2

    raw_issues = parsed.get("issues") if isinstance(parsed, dict) else parsed
    if isinstance(parsed, dict):
        complete_val = parsed.get("complete")
        if (complete_val is not None and complete_val is not True) or parsed.get("error"):
            reason = str(parsed.get("error") or "incomplete fetch")
            print("linear_diff_status: partial_input")
            print(f"linear_diff_reason: {reason}")
            return 2
    if not isinstance(raw_issues, list):
        print("linear_diff_status: invalid_schema", file=sys.stderr)
        return 2

    today_issues = []
    for item in raw_issues:
        norm = _normalize_issue(item)
        if norm:
            today_issues.append(norm)

    if isinstance(parsed, dict):
        expected = parsed.get("expected_count")
        if isinstance(expected, int) and not isinstance(expected, bool) and expected != len(today_issues):
            print("linear_diff_status: partial_input")
            print(f"linear_diff_reason: expected_count {expected} != parsed {len(today_issues)}")
            return 2

    confirm_empty = isinstance(parsed, dict) and bool(parsed.get("confirm_empty"))
    today_open = sum(1 for it in today_issues if not _is_done_state(it["state"]))
    prev_open = sum(
        1
        for p in ((baseline or {}).get("issues") or [])
        if isinstance(p, dict) and not _is_done_state(str(p.get("state") or ""))
    )
    if prev_open >= 3 and today_open == 0 and not confirm_empty:
        print("linear_diff_status: partial_input")
        print(f"linear_diff_reason: unexpected drop from {prev_open} open issues to 0 without confirm_empty")
        return 2

    diff = compute_diff(today_issues, baseline, baseline_date, target_date)

    if not args.dry_run:
        snap_path = os.path.join(snap_dir, f"{target_date}.json")
        _write_json_atomic(snap_path, {
            "version": 1,
            "date": target_date,
            "saved_at": dt.datetime.now(TZ).isoformat(timespec="seconds"),
            "issues": today_issues,
        })
        _prune_old_snapshots(snap_dir, target_date)

    if args.json:
        print(json.dumps(diff, ensure_ascii=False, indent=2))
    else:
        print(format_kv(diff))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
