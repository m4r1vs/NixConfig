import argparse
import datetime as dt
import json
import os
import re
import shutil
import sys
import tempfile
from zoneinfo import ZoneInfo

CHECKBOX_LINE_RE = re.compile(r"^([ \t]*)- \[[ xX]\]\s+")
FENCE_RE = re.compile(r"^\s*(```|~~~)")
# Older notes have the wrap-up at the second level and its parts at the third.
WRAPUP_RE = re.compile(r"^##? Evening Wrap-Up[ \t]*$")
HEADING_RE = re.compile(r"^(#{1,6})\s+(.*?)[ \t]*$")
WRAPUP_PARTS = {"Accomplished", "Commits & Code", "Work & Reviews", "Carried Over & Open Loops"}
TOP_CHECKBOX_RE = re.compile(r"^([ \t]*)- \[([ xX])\]")


def shift_headings(lines: list[str]) -> list[str]:
    """Move the headings so that the highest ones are at the second level."""
    found = {}
    in_fence = False
    for i, ln in enumerate(lines):
        if FENCE_RE.match(ln):
            in_fence = not in_fence
        elif not in_fence:
            m = HEADING_RE.match(ln)
            if m:
                found[i] = (len(m.group(1)), m.group(2))
    if not found:
        return lines
    shift = 2 - min(level for level, _ in found.values())
    return [
        "#" * min(6, found[i][0] + shift) + " " + found[i][1] if i in found else ln
        for i, ln in enumerate(lines)
    ]


def sanitize_wrapup_body(raw: str) -> str:
    lines = raw.replace("\r\n", "\n").splitlines()
    while lines and not lines[0].strip():
        lines.pop(0)
    if lines and WRAPUP_RE.match(lines[0]):
        lines.pop(0)
    while lines and not lines[0].strip():
        lines.pop(0)
    while lines and not lines[-1].strip():
        lines.pop()
    if not lines:
        raise ValueError("Refusing to write empty Evening Wrap-Up body")
    cleaned = [CHECKBOX_LINE_RE.sub(r"\1- ", ln) for ln in shift_headings(lines)]
    return "# Evening Wrap-Up\n\n" + "\n".join(cleaned)


def extract_rollover_tasks(journal_dir: str, target_date: str) -> list[str]:
    if not journal_dir or not os.path.isdir(journal_dir):
        return []
    prior = sorted(
        fn for fn in os.listdir(journal_dir)
        if re.match(r"^\d{4}-\d{2}-\d{2}\.md$", fn) and fn < f"{target_date}.md"
    )
    if not prior:
        return []
    with open(os.path.join(journal_dir, prior[-1]), "r", encoding="utf-8") as fh:
        lines = fh.read().splitlines()
    idx = 0
    if lines and lines[0].strip() == "---":
        idx = 1
        while idx < len(lines) and lines[idx].strip() != "---":
            idx += 1
        if idx < len(lines):
            idx += 1
    out = []
    skip_subtree = False
    for ln in lines[idx:]:
        if ln.startswith("## ") or ln.rstrip() in ("# Morning Brief", "# Evening Wrap-Up"):
            break
        m = TOP_CHECKBOX_RE.match(ln)
        if m:
            indent, state = m.group(1), m.group(2).lower()
            if not indent:
                skip_subtree = state == "x"
                if not skip_subtree:
                    out.append(ln)
            elif not skip_subtree and state != "x":
                out.append(ln)
        elif ln.strip() == "" and out and not skip_subtree:
            out.append(ln)
    while out and not out[-1].strip():
        out.pop()
    return out


def replace_or_append_wrapup(existing: str, block: str) -> str:
    lines = existing.splitlines(keepends=True)
    n = len(lines)
    idx = 0
    if lines and lines[0].rstrip("\r\n") == "---":
        idx = 1
        while idx < n and lines[idx].rstrip("\r\n") != "---":
            idx += 1
        if idx < n:
            idx += 1

    parts = WRAPUP_PARTS | {ln[3:].strip() for ln in block.splitlines() if ln.startswith("## ")}
    in_fence = False
    fence_char = ""
    start = None
    end = n
    for i in range(idx, n):
        raw = lines[i].rstrip("\r\n")
        fm = FENCE_RE.match(raw)
        if fm:
            marker = fm.group(1)
            if not in_fence:
                in_fence = True
                fence_char = marker
            elif marker.startswith(fence_char[0]):
                in_fence = False
            continue
        if in_fence:
            continue
        if start is None:
            if WRAPUP_RE.match(raw):
                start = i
        else:
            # Anything that is not a known part may be a note of the user.
            m = HEADING_RE.match(raw)
            if m and (len(m.group(1)) == 1 or (len(m.group(1)) == 2 and m.group(2) not in parts)):
                end = i
                break

    if start is not None:
        prefix = "".join(lines[:start])
        suffix = "".join(lines[end:])
        mid = block + ("\n\n" if suffix else "\n")
        return prefix + mid + suffix

    prefix = existing.rstrip("\r\n")
    sep = "\n\n" if prefix else ""
    return prefix + sep + block + "\n"


def write_atomic(path: str, content: str) -> None:
    parent = os.path.dirname(os.path.abspath(path))
    os.makedirs(parent, mode=0o755, exist_ok=True)
    existed = os.path.exists(path)
    fd, tmp = tempfile.mkstemp(prefix=".tmp-journal-", dir=parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(content)
            fh.flush()
            os.fsync(fh.fileno())
        if existed:
            shutil.copymode(path, tmp)
        else:
            os.chmod(tmp, 0o644)
        os.replace(tmp, path)
    except Exception:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--date", required=True)
    parser.add_argument("--source", choices=("scheduled", "on-demand"), default="on-demand")
    parser.add_argument("--journal-path", required=True)
    parser.add_argument("--state-file", required=True)
    parser.add_argument("--no-stamp", action="store_true")
    args = parser.parse_args()

    body = sys.stdin.read()
    block = sanitize_wrapup_body(body)

    if os.path.isfile(args.journal_path):
        with open(args.journal_path, "r", encoding="utf-8") as fh:
            existing = fh.read()
        updated = replace_or_append_wrapup(existing, block)
    else:
        journal_dir = os.path.dirname(os.path.abspath(args.journal_path))
        rollover = extract_rollover_tasks(journal_dir, args.date)
        header = f"---\njournal: Journal\njournal-date: {args.date}\n---\n# Gedanken\n# TODOs\n"
        tasks_part = ("\n".join(rollover) + "\n\n") if rollover else "\n"
        updated = header + tasks_part + block + "\n"

    write_atomic(args.journal_path, updated)

    if not args.no_stamp:
        tz = ZoneInfo(os.environ.get("WORKDAY_TZ") or os.environ.get("TZ") or "Europe/Berlin")
        stamp = {
            "date": args.date,
            "completed_at": dt.datetime.now(tz).isoformat(timespec="seconds"),
            "source": args.source,
            "journal_path": args.journal_path,
        }
        s_parent = os.path.dirname(os.path.abspath(args.state_file))
        os.makedirs(s_parent, mode=0o700, exist_ok=True)
        fd, tmp = tempfile.mkstemp(prefix=".tmp-stamp-", dir=s_parent)
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                fh.write(json.dumps(stamp, ensure_ascii=False) + "\n")
                fh.flush()
                os.fsync(fh.fileno())
            os.chmod(tmp, 0o600)
            os.replace(tmp, args.state_file)
        except Exception:
            if os.path.exists(tmp):
                os.unlink(tmp)
            raise

    sys.stdout.write(args.journal_path + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
