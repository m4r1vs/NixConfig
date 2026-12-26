import argparse
import datetime as dt
import json
import os
import re
import sqlite3
import urllib.parse
from zoneinfo import ZoneInfo

TZ = ZoneInfo(os.environ.get("PREVIOUS_BRIEFS_TZ", os.environ.get("TZ", "Europe/Berlin")))
DEFAULT_DAYS = 5
MAX_TOTAL_CHARS = 6800
EXCERPT_LIMITS = (1600, 1100, 800)
WIDGET_SLOT_RE = re.compile(r"^\s*::widget\[[A-Za-z0-9_-]+\]\s*$", re.M)
MD_LINK_RE = re.compile(r"\[([^\]]+)\]\((https?://[^)\s]+)\)")


def _clean_text(raw: str) -> str:
    txt = WIDGET_SLOT_RE.sub("", raw or "")
    txt = re.sub(r"\r\n?", "\n", txt)
    txt = re.sub(r"\n{3,}", "\n\n", txt)
    return txt.strip()


def _shorten_links(text: str) -> str:
    def repl(match: re.Match) -> str:
        label = match.group(1).strip()
        host = urllib.parse.urlsplit(match.group(2).strip()).netloc.lower()
        if host.startswith("www."):
            host = host[4:]
        return f"{label} ({host})" if host else label

    return MD_LINK_RE.sub(repl, text)


def _extract_links(text: str, limit: int = 8) -> list[str]:
    seen = set()
    out = []
    for m in MD_LINK_RE.finditer(text or ""):
        label = re.sub(r"\s+", " ", m.group(1)).strip()
        url = m.group(2).strip()
        if not label or url in seen:
            continue
        seen.add(url)
        host = urllib.parse.urlsplit(url).netloc.lower()
        if host.startswith("www."):
            host = host[4:]
        out.append(f"{label} ({host})" if host else label)
        if len(out) >= limit:
            break
    return out


def _truncate(text: str, max_chars: int) -> str:
    s = text.strip()
    if len(s) <= max_chars:
        return s
    cut = s[: max_chars - 1].rstrip()
    last_space = cut.rfind(" ")
    if last_space > max_chars // 2:
        cut = cut[:last_space].rstrip(" ,;:-–—")
    return cut + "…"


def _extract_widgets_meta(widgets_json: str) -> tuple[list[dict], list[dict]]:
    nudges: list[dict] = []
    albums: list[dict] = []
    try:
        widgets = json.loads(widgets_json or "[]")
    except Exception:
        return nudges, albums
    if not isinstance(widgets, list):
        return nudges, albums
    for w in widgets:
        if not isinstance(w, dict):
            continue
        kind = str(w.get("kind") or w.get("type") or "").strip().lower()
        data = w.get("data") if isinstance(w.get("data"), dict) else {}
        if kind == "day_plan":
            raw_nudges = data.get("replyNudges") or data.get("reply_nudges") or []
            if isinstance(raw_nudges, list):
                for n in raw_nudges:
                    if not isinstance(n, dict):
                        continue
                    nudges.append(
                        {
                            "channel": str(n.get("channel") or "").strip(),
                            "sender": str(n.get("sender") or "").strip(),
                            "kind": str(n.get("kind") or "unanswered").strip(),
                            "age": str(n.get("age") or "").strip(),
                            "selected": bool(n.get("selected", True)),
                            "summary": re.sub(r"\s+", " ", str(n.get("summary") or "")).strip(),
                        }
                    )
        elif kind == "album_of_the_day":
            artist = str(data.get("artist") or "").strip()
            album = str(data.get("album") or data.get("title") or "").strip()
            genre = str(data.get("genre") or "").strip()
            if artist or album:
                albums.append({"artist": artist, "album": album, "genre": genre})
    return nudges, albums


def collect_previous_briefs(db_path: str, target_date: str, days: int = DEFAULT_DAYS) -> dict:
    if not db_path or not os.path.isfile(db_path):
        return {"status": "none", "briefs": [], "nudges": [], "albums": []}

    try:
        uri = f"file:{urllib.parse.quote(os.path.abspath(db_path))}?mode=ro"
        conn = sqlite3.connect(uri, uri=True, timeout=3.0)
        conn.row_factory = sqlite3.Row
        rows = conn.execute(
            """
            SELECT t.id, t.created_at, t.answer, t.widgets_json
            FROM turns t
            LEFT JOIN schedules s ON t.schedule_id = s.id
            WHERE t.status = 'completed'
              AND length(trim(t.answer)) > 0
              AND (
                s.name = 'morning-digest'
                OR t.answer LIKE '# Morning Brief%'
              )
            ORDER BY t.created_at DESC, t.id DESC
            LIMIT 30
            """
        ).fetchall()
        conn.close()
    except Exception:
        return {"status": "unavailable", "briefs": [], "nudges": [], "albums": []}

    selected_rows = []
    seen_dates = set()
    for row in rows:
        created_ms = int(row["created_at"] or 0)
        if created_ms <= 0:
            continue
        local_date = dt.datetime.fromtimestamp(created_ms / 1000.0, tz=TZ).date().isoformat()
        if local_date >= target_date or local_date in seen_dates:
            continue
        seen_dates.add(local_date)
        selected_rows.append((local_date, row["answer"] or "", row["widgets_json"] or "[]"))
        if len(selected_rows) >= days:
            break

    if not selected_rows:
        return {"status": "none", "briefs": [], "nudges": [], "albums": []}

    briefs = []
    all_nudges = []
    all_albums = []
    for idx, (bdate, answer, widgets_json) in enumerate(selected_rows):
        nudges, albums = _extract_widgets_meta(widgets_json)
        for n in nudges:
            all_nudges.append({"date": bdate, **n})
        for a in albums:
            all_albums.append({"date": bdate, **a})

        cleaned = _clean_text(answer)
        links = _extract_links(cleaned, limit=12)
        if idx < len(EXCERPT_LIMITS):
            excerpt = _truncate(_shorten_links(cleaned), EXCERPT_LIMITS[idx])
        else:
            first_lines = [ln.strip() for ln in cleaned.splitlines() if ln.strip()]
            head = " ".join(first_lines[:2])
            excerpt = _truncate(_shorten_links(head), 320)
        briefs.append({"date": bdate, "excerpt": excerpt, "links": links})

    return {
        "status": "ok",
        "briefs": briefs,
        "nudges": all_nudges,
        "albums": all_albums,
    }


def format_kv(result: dict, max_total_chars: int = MAX_TOTAL_CHARS) -> str:
    status = result.get("status", "none")
    briefs = result.get("briefs") or []
    nudges = result.get("nudges") or []
    albums = result.get("albums") or []

    lines = [
        f"previous_briefs_status: {status}",
        f"previous_briefs_count: {len(briefs)}",
    ]
    if status != "ok" or not briefs:
        return "\n".join(lines)

    if albums:
        lines.append("previous_albums:")
        for a in albums:
            genre = f" ({a['genre']})" if a.get("genre") else ""
            lines.append(f"- [{a['date']}] {a['artist']} — {a['album']}{genre}")
    else:
        lines.append("previous_albums: none")

    if nudges:
        lines.append("previous_nudges:")
        for n in nudges:
            age = f", age={n['age']}" if n.get("age") else ""
            sel = "selected" if n.get("selected") else "unchecked"
            ch = n.get("channel") or "msg"
            lines.append(
                f"- [{n['date']}] {ch} · {n['sender']} ({n['kind']}{age}, {sel}): {n['summary']}"
            )
    else:
        lines.append("previous_nudges: none")

    lines.append("previous_briefs:")
    used = sum(len(ln) + 1 for ln in lines)
    for b in briefs:
        header = f"--- {b['date']} ---"
        body = b["excerpt"]
        missing_links = [lk for lk in b["links"] if lk.split(" (", 1)[0] not in body]
        if missing_links:
            body += "\nAlso linked: " + "; ".join(missing_links)
        block = f"{header}\n{body}"
        remaining = max_total_chars - used
        if remaining < 120:
            break
        if len(block) > remaining:
            block = _truncate(block, remaining)
        lines.append(block)
        used += len(block) + 1

    return "\n".join(lines)


def main() -> int:
    ap = argparse.ArgumentParser(
        description="Read recent completed Morning Briefs and surfaced nudges from history.db."
    )
    ap.add_argument("--db", required=True, help="Path to hey-computer history.db")
    ap.add_argument("--date", help="Target YYYY-MM-DD (briefs strictly before this date are included)")
    ap.add_argument("--days", type=int, default=DEFAULT_DAYS, help="Maximum prior briefs to include")
    ap.add_argument("--max-chars", type=int, default=MAX_TOTAL_CHARS, help="Output character budget")
    ap.add_argument("--json", action="store_true", help="Emit JSON output")
    args = ap.parse_args()

    target_date = args.date or dt.datetime.now(TZ).date().isoformat()
    dt.date.fromisoformat(target_date)
    result = collect_previous_briefs(args.db, target_date, days=max(1, args.days))

    if args.json:
        print(json.dumps(result, ensure_ascii=False, indent=2))
    else:
        print(format_kv(result, max_total_chars=max(500, args.max_chars)))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
