import datetime as dt
import json
import os
import re
import subprocess
import sys
from zoneinfo import ZoneInfo

SKIP_DIRS = {".git", "node_modules", "target", "dist", "build", ".direnv", "worktrees", ".cargo"}
ZSH_GEN_PREFIX = "Convert the following request into a single runnable zsh command"
CHECKBOX_RE = re.compile(r"^([ \t]*)- \[([ xX])\]\s+(.*)$")
CHECKBOX_PREFIX_RE = re.compile(r"^\s*[-*]\s+\[.\]\s+")
HEADING_RE = re.compile(r"^(#{1,6})\s+(.*?)[ \t]*$")
FENCE_RE = re.compile(r"^\s*(```|~~~)")
MAX_OPEN_TODOS = 100
GENERATED_SECTIONS = {"Day Plan", "Morning Brief", "Evening Wrap-Up"}


def normalize(text: str) -> str:
    return re.sub(r"\s+", " ", CHECKBOX_PREFIX_RE.sub("", text)).strip().lower()


def discover_git_repos(roots: list[str]) -> list[str]:
    seen_common = set()
    repos = []

    def check_repo(path: str) -> None:
        if not os.path.exists(os.path.join(path, ".git")):
            return
        try:
            res = subprocess.run(
                ["git", "-C", path, "rev-parse", "--git-common-dir"],
                capture_output=True,
                text=True,
                timeout=2,
            )
            if res.returncode != 0:
                return
            common = res.stdout.strip()
            if not os.path.isabs(common):
                common = os.path.join(path, common)
            canon = os.path.realpath(common)
            if canon not in seen_common:
                seen_common.add(canon)
                repos.append(path)
        except Exception:
            pass

    for root in roots:
        root = os.path.expanduser(root)
        if not os.path.isdir(root):
            continue
        if os.path.exists(os.path.join(root, ".git")):
            check_repo(root)
            continue
        try:
            for entry in sorted(os.scandir(root), key=lambda e: e.name.lower()):
                if not entry.is_dir() or entry.name in SKIP_DIRS or entry.name.startswith("."):
                    continue
                check_repo(entry.path)
                if not os.path.exists(os.path.join(entry.path, ".git")):
                    try:
                        for sub in sorted(os.scandir(entry.path), key=lambda e: e.name.lower()):
                            if not sub.is_dir() or sub.name in SKIP_DIRS or sub.name.startswith("."):
                                continue
                            check_repo(sub.path)
                    except Exception:
                        pass
        except Exception:
            pass
    return repos


def collect_git_commits(roots: list[str], authors: list[str], target_date: str) -> tuple[list[str], int]:
    repos = discover_git_repos(roots)
    since_arg = f"--since={target_date} 00:00:00"
    until_arg = f"--until={target_date} 23:59:59"
    author_args = [f"--author={re.escape(a)}" for a in authors if a]
    lines = []
    total_commits = 0
    for repo in repos:
        cmd = [
            "git",
            "-C",
            repo,
            "log",
            "--branches",
            "HEAD",
            "--no-merges",
            since_arg,
            until_arg,
            "--date=format:%H:%M",
            "--format=%h\x1f%cd\x1f%D\x1f%s",
            "-n",
            "25",
        ] + author_args
        try:
            res = subprocess.run(cmd, capture_output=True, text=True, timeout=2)
            if res.returncode != 0 or not res.stdout.strip():
                continue
            entries = [ln for ln in res.stdout.splitlines() if ln.strip()]
            if not entries:
                continue
            total_commits += len(entries)
            repo_label = os.path.basename(os.path.abspath(repo))
            parent_label = os.path.basename(os.path.dirname(os.path.abspath(repo)))
            if parent_label not in ("Projects", os.path.basename(os.path.expanduser("~"))):
                repo_label = f"{parent_label}/{repo_label}"
            shown = entries[:15]
            for ln in shown:
                if len(lines) >= 60:
                    break
                parts = ln.split("\x1f", 3)
                if len(parts) == 4:
                    h, tm, refs, subj = parts
                    ref_tag = f" ({refs})" if refs else ""
                    lines.append(f"- [{tm}] {repo_label} {h}{ref_tag}: {subj[:110]}")
            if len(entries) > 15 and len(lines) < 60:
                lines.append(f"- {repo_label}: (+{len(entries) - 15} more commits)")
        except Exception:
            continue
    return lines, total_commits


def collect_recall(hc_bin: str, target_date: str) -> tuple[list[str], int]:
    try:
        res = subprocess.run(
            [hc_bin, "recall", "--on", target_date, "--user-only", "--sort", "recent", "--limit", "30", "--json", "--plain"],
            capture_output=True,
            text=True,
            timeout=5,
        )
        if res.returncode != 0 or not res.stdout.strip():
            return [], 0
        data = json.loads(res.stdout)
        turns = data if isinstance(data, list) else (data.get("turns") or data.get("results") or data.get("items") or [])
    except Exception:
        return [], 0

    filtered = []
    for t in turns:
        if not isinstance(t, dict):
            continue
        req = re.sub(r"\s+", " ", str(t.get("request") or t.get("prompt") or "")).strip()
        ans = re.sub(r"\s+", " ", str(t.get("answer") or t.get("response") or "")).strip()
        if not req or req.startswith(ZSH_GEN_PREFIX):
            continue
        filtered.append((t, req, ans))

    filtered.reverse()
    out = []
    total_chars = 0
    for t, req, ans in filtered[:20]:
        tid = t.get("id") or "?"
        origin = t.get("origin") or "ask"
        ts_str = str(t.get("created_local") or "")
        hhmm = ts_str[11:16] if len(ts_str) >= 16 else (str(t.get("time") or "")[:5] or "??:??")
        line = f"- [{hhmm}, #{tid}, {origin}] Q: {req[:120]} -> A: {ans[:140]}"
        if total_chars + len(line) > 3500:
            break
        out.append(line)
        total_chars += len(line)
    return out, len(filtered)


def parse_tasks(text: str) -> tuple[list[str], list[tuple[str, str, int]], set[str], list[str]]:
    """Read the todos of a note, except for those in the sections we write.

    Returns the finished ones, the open ones as (section, todo, number of open
    subtodos), the normalized text of all open ones, and the headings.
    """
    lines = text.splitlines()
    idx = 0
    if lines and lines[0].strip() == "---":
        idx = 1
        while idx < len(lines) and lines[idx].strip() != "---":
            idx += 1
        if idx < len(lines):
            idx += 1

    completed = []
    unticked = []
    unticked_norm = set()
    sections = []
    section = ""
    skip_level = 0
    last_parent = None
    parent_is_open = False
    in_fence = False
    for ln in lines[idx:]:
        if FENCE_RE.match(ln):
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        h = HEADING_RE.match(ln)
        if h:
            level, title = len(h.group(1)), h.group(2)
            if skip_level and level > skip_level:
                continue
            skip_level = level if title in GENERATED_SECTIONS else 0
            section = "" if title == "TODOs" else title
            last_parent = None
            if level <= 2:
                sections.append(ln.strip())
            continue
        if skip_level:
            continue
        m = CHECKBOX_RE.match(ln)
        if not m:
            continue
        indent, state, body = m.group(1), m.group(2).lower(), m.group(3).strip()
        if not indent:
            last_parent = body
            parent_is_open = state != "x"
        if state == "x":
            if indent and last_parent:
                completed.append(f"{last_parent} > {body}")
            else:
                completed.append(body)
            continue
        unticked_norm.add(normalize(body))
        if indent and last_parent and parent_is_open and unticked:
            sec, parent, subs = unticked[-1]
            unticked[-1] = (sec, parent, subs + 1)
        else:
            unticked.append((section, body, 0))
    return completed, unticked, unticked_norm, sections


def main() -> int:
    if len(sys.argv) != 7:
        return 2
    target_date, state_dir, vault_dir, hc_bin, authors_file, trigger = sys.argv[1:7]

    try:
        workday = json.load(sys.stdin)
        if not isinstance(workday, dict):
            workday = {}
    except Exception:
        workday = {}

    try:
        with open(authors_file, "r", encoding="utf-8") as fh:
            authors = json.load(fh)
    except Exception:
        authors = []

    if "HEY_COMPUTER_GIT_ROOTS" in os.environ:
        roots_env = os.environ["HEY_COMPUTER_GIT_ROOTS"].strip()
        roots = [r for r in roots_env.split(":") if r] if roots_env else []
    else:
        home = os.path.expanduser("~")
        roots = [os.path.join(home, "NixConfig"), os.path.join(home, "Projects")]

    commits, commit_count = collect_git_commits(roots, authors, target_date)
    recall_lines, recall_count = collect_recall(hc_bin, target_date)

    prev_wrapup = "none"
    wrap_state_file = os.path.join(state_dir, "evening-wrapup.json")
    if os.path.isfile(wrap_state_file):
        try:
            with open(wrap_state_file, "r", encoding="utf-8") as fh:
                ws = json.load(fh)
            if ws.get("date") == target_date:
                prev_wrapup = f"{ws.get('completed_at', '?')} ({ws.get('source', '?')})"
        except Exception:
            pass

    journal_dir = os.path.join(vault_dir, "Journal") if vault_dir else ""
    journal_path = os.path.join(journal_dir, f"{target_date}.md") if journal_dir else ""
    journal_exists = bool(journal_path and os.path.isfile(journal_path))

    completed_today = []
    unticked_today = []
    unticked_norm = set()
    sections = []
    if journal_exists:
        try:
            with open(journal_path, "r", encoding="utf-8") as fh:
                completed_today, unticked_today, unticked_norm, sections = parse_tasks(fh.read())
        except Exception:
            pass

    roter_faden = "none"
    plan_completed = []
    plan_remaining = []
    plan_file = os.path.join(state_dir, f"day-plan-{target_date}.json")
    if os.path.isfile(plan_file):
        try:
            with open(plan_file, "r", encoding="utf-8") as fh:
                dp = json.load(fh)
            if isinstance(dp, dict) and dp.get("date", target_date) == target_date:
                roter_faden = re.sub(r"\s+", " ", str(dp.get("roter_faden") or dp.get("roterFaden") or "")).strip() or "none"
                for item in (dp.get("planned_items") or []):
                    txt = item if isinstance(item, str) else (item.get("text") or item.get("title") or "" if isinstance(item, dict) else "")
                    txt = re.sub(r"\s+", " ", txt).strip()
                    if not txt:
                        continue
                    norm = normalize(txt)
                    if norm in unticked_norm or any(norm in u for u in unticked_norm):
                        plan_remaining.append(txt)
                    else:
                        plan_completed.append(txt)
        except Exception:
            pass

    pending_checkins = []
    try:
        sres = subprocess.run([hc_bin, "schedule", "list", "--all", "--json"], capture_output=True, text=True, timeout=4)
        if sres.returncode == 0 and sres.stdout.strip():
            jobs = json.loads(sres.stdout)
            if isinstance(jobs, list):
                for j in jobs:
                    name = str(j.get("name") or "")
                    if name.startswith("day-plan-checkin-") and j.get("enabled", True):
                        spec = str(j.get("schedule_spec") or "")
                        nrl = str(j.get("next_run_local") or "")
                        if spec.startswith(f"at {target_date} ") or nrl.startswith(f"{target_date} "):
                            pending_checkins.append(name)
    except Exception:
        pass

    tz = ZoneInfo(os.environ.get("WORKDAY_TZ") or os.environ.get("TZ") or "Europe/Berlin")
    now_local = dt.datetime.now(tz).strftime("%Y-%m-%d %H:%M")

    lines = [
        f"date: {target_date}",
        f"now: {now_local}",
        f"source_trigger: {trigger}",
        f"workday_status: {workday.get('status', 'unknown')}",
        f"work_windows: {workday.get('work_windows', 'none')}",
        f"work_mode: {workday.get('work_mode', 'none')}",
        f"previous_wrapup: {prev_wrapup}",
        f"journal_path: {journal_path or 'none'}",
        f"journal_exists: {'true' if journal_exists else 'false'}",
        f"existing_sections: {', '.join(sections) if sections else 'none'}",
        f"has_evening_wrapup: {'true' if any(s.lstrip('# ') == 'Evening Wrap-Up' for s in sections) else 'false'}",
        f"roter_faden: {roter_faden}",
        f"commit_count: {commit_count}",
        f"recall_count: {recall_count}",
        f"open_todo_count: {len(unticked_norm)}",
        f"pending_checkins: {', '.join(pending_checkins) if pending_checkins else 'none'}",
    ]
    if commits:
        lines.append("git_commits:")
        lines.extend(commits)
    else:
        lines.append("git_commits: none")
    if recall_lines:
        lines.append("recall_today:")
        lines.extend(recall_lines)
    else:
        lines.append("recall_today: none")
    if completed_today:
        lines.append("completed_today:")
        lines.extend(f"- {c}" for c in completed_today[:40])
    if plan_completed:
        lines.append("plan_completed:")
        lines.extend(f"- {p}" for p in plan_completed)
    if plan_remaining:
        lines.append("plan_remaining:")
        lines.extend(f"- {p}" for p in plan_remaining)
    if unticked_today:
        # The rollover moves todos, so their age is unknown here.
        lines.append("open_todos (all, not only those from today):")
        for sec, body, subs in unticked_today[:MAX_OPEN_TODOS]:
            label = f"[{sec}] " if sec else ""
            more = f" (+{subs} open subtodos)" if subs else ""
            lines.append(f"- {label}{body[:160]}{more}")
        if len(unticked_today) > MAX_OPEN_TODOS:
            lines.append(f"- ... and {len(unticked_today) - MAX_OPEN_TODOS} more")

    sys.stdout.write("\n".join(lines) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
