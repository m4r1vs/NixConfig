import datetime as dt
import hashlib
import json
import os
import re
import sys
import tempfile
from zoneinfo import ZoneInfo

STANDUP_RE = re.compile(r"\b(?:stand[\s-]?up|daily)\b", re.IGNORECASE)
ARBEIT_RE = re.compile(r"^arbeit(?:\b|[\s:–—-]|$)", re.IGNORECASE)
TIME_RE = re.compile(r"^(\d{1,2}):(\d{2})$")
PERSONAL_MARKER_RE = re.compile(
    r"\b(?:arzt|zahnarzt|doctor|dentist|friseur|barber|behörde|bürgeramt|handwerker|privat|personal|familie|family|geburtstag|birthday|abendessen|dinner|kino|konzert)\b",
    re.IGNORECASE,
)
WORK_MARKER_RE = re.compile(
    r"(?:meet\.google\.com|zoom\.us|teams\.microsoft\.com|\b(?:1:1|sync|retro|planning|sprint|standup|daily|review|meetovo)\b|\b[A-Z]{2,10}-\d+\b)",
    re.IGNORECASE,
)


def sanitize_val(s: str) -> str:
    return re.sub(r"[\r\n\t]+", " ", (s or "")).strip()


def write_json_atomic(path: str, data: dict) -> None:
    parent = os.path.dirname(os.path.abspath(path))
    os.makedirs(parent, mode=0o700, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".tmp-pre-meeting-", dir=parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(json.dumps(data, ensure_ascii=False) + "\n")
            fh.flush()
            os.fsync(fh.fileno())
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)
    except Exception:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise


def parse_work_windows(raw: str, day_date: dt.date, tz: ZoneInfo) -> list[tuple[dt.datetime, dt.datetime]]:
    if not raw or raw == "none":
        return []
    windows = []
    for chunk in raw.split(","):
        m = re.search(r"(\d{1,2}:\d{2})\s*[–-]\s*(\d{1,2}:\d{2})", chunk.strip())
        if not m:
            continue
        sh, sm = map(int, m.group(1).split(":"))
        eh, em = map(int, m.group(2).split(":"))
        sdt = dt.datetime(day_date.year, day_date.month, day_date.day, sh, sm, tzinfo=tz)
        edt = dt.datetime(day_date.year, day_date.month, day_date.day, eh, em, tzinfo=tz)
        if edt <= sdt:
            edt += dt.timedelta(days=1)
        windows.append((sdt, edt))
    return windows


def main() -> int:
    if len(sys.argv) != 5:
        return 2
    events_tsv, seen_path, day_plan_path, skip_patterns_path = sys.argv[1:5]

    tz_name = os.environ.get("WORKDAY_TZ") or os.environ.get("TZ") or "Europe/Berlin"
    tz = ZoneInfo(tz_name)
    now_iso = os.environ.get("PRE_MEETING_NOW_ISO", "").strip()
    if now_iso:
        now_dt = dt.datetime.fromisoformat(now_iso)
        if now_dt.tzinfo is None:
            now_dt = now_dt.replace(tzinfo=tz)
        else:
            now_dt = now_dt.astimezone(tz)
    else:
        now_dt = dt.datetime.now(tz)

    now_epoch = now_dt.timestamp()
    today_str = now_dt.date().isoformat()

    min_secs = int(os.environ.get("PRE_MEETING_LOOKAHEAD_MIN_SECS", "300"))
    max_secs = int(os.environ.get("PRE_MEETING_LOOKAHEAD_MAX_SECS", "660"))
    max_cache_age = int(os.environ.get("PRE_MEETING_MAX_CACHE_AGE_SECS", "3600"))
    work_enabled = os.environ.get("PRE_MEETING_WORK_ENABLED", "1") == "1"
    pre_daily_enabled = os.environ.get("PRE_MEETING_PRE_DAILY_ENABLED", "1") == "1"
    manual = os.environ.get("HEY_COMPUTER_SCHEDULE_MANUAL", "0") == "1"
    dry_run = os.environ.get("PRE_MEETING_DRY_RUN", "0") == "1"

    try:
        workday = json.load(sys.stdin)
        if not isinstance(workday, dict):
            workday = {}
    except Exception:
        workday = {}

    if workday.get("date") != today_str:
        if not work_enabled:
            workday = {"status": "day_off", "work_windows": "none", "standup_window": "none"}
        elif now_dt.weekday() >= 5:
            workday = {"status": "day_off", "work_windows": "none", "standup_window": "none"}
        else:
            workday = {"status": "unknown", "work_windows": "none", "standup_window": "none"}

    if not os.path.isfile(events_tsv) or os.path.getsize(events_tsv) == 0:
        sys.stdout.write(json.dumps({"meetings": []}) + "\n")
        return 0

    fetched_marker = os.path.join(os.path.dirname(events_tsv), "fetched")
    mtimes = [os.path.getmtime(events_tsv)]
    if os.path.exists(fetched_marker):
        mtimes.append(os.path.getmtime(fetched_marker))
    cache_mtime = max(mtimes)
    if not manual and max_cache_age > 0 and (now_epoch - cache_mtime) > max_cache_age:
        sys.stdout.write(json.dumps({"meetings": []}) + "\n")
        return 0

    try:
        with open(skip_patterns_path, "r", encoding="utf-8") as fh:
            raw_pats = json.load(fh)
        skip_regexes = [re.compile(p, re.IGNORECASE) for p in raw_pats if isinstance(p, str)]
    except Exception:
        skip_regexes = []

    day_plan_titles = set()
    if day_plan_path and os.path.isfile(day_plan_path):
        try:
            with open(day_plan_path, "r", encoding="utf-8") as fh:
                dp = json.load(fh)
            if isinstance(dp, dict) and dp.get("date", today_str) == today_str:
                for key in ("calendar_blocks", "calendarBlocks", "calendar_event_ids"):
                    items = dp.get(key)
                    if isinstance(items, list):
                        for it in items:
                            if isinstance(it, dict):
                                t = sanitize_val(str(it.get("title") or it.get("summary") or ""))
                                if t:
                                    day_plan_titles.add(t.lower())
                            elif isinstance(it, str):
                                t = sanitize_val(it)
                                if t:
                                    day_plan_titles.add(t.lower())
        except Exception:
            pass

    try:
        with open(events_tsv, "r", encoding="utf-8") as fh:
            lines = fh.read().splitlines()
    except Exception:
        sys.stdout.write(json.dumps({"meetings": []}) + "\n")
        return 0

    parsed_events = []
    tsv_arbeit_windows = []
    for raw_line in lines:
        if not raw_line.strip():
            continue
        cols = raw_line.split("\t")
        first = cols[0].strip().lower()
        if first in ("start_date", "start date"):
            continue
        if len(cols) >= 6 and cols[4].strip().startswith(("http://", "https://")):
            s_date, s_time, e_date, e_time, link, title = cols[0], cols[1], cols[2], cols[3], cols[4], cols[5]
        elif len(cols) >= 5:
            s_date, s_time, e_date, e_time, link, title = cols[0], cols[1], cols[2], cols[3], "", cols[4]
        else:
            continue

        s_date = s_date.strip()
        s_time = s_time.strip()
        e_date = (e_date or s_date).strip()
        e_time = e_time.strip()
        title = sanitize_val(title)
        link = sanitize_val(link)

        if not s_date or not s_time or not e_time or not title:
            continue
        m_st = TIME_RE.match(s_time)
        m_et = TIME_RE.match(e_time)
        if not m_st or not m_et:
            continue
        if s_date != e_date and s_time == "00:00" and e_time == "00:00":
            continue

        try:
            sd = dt.date.fromisoformat(s_date)
            ed = dt.date.fromisoformat(e_date)
            start_dt = dt.datetime(sd.year, sd.month, sd.day, int(m_st.group(1)), int(m_st.group(2)), tzinfo=tz)
            end_dt = dt.datetime(ed.year, ed.month, ed.day, int(m_et.group(1)), int(m_et.group(2)), tzinfo=tz)
        except Exception:
            continue

        if s_date == today_str and ARBEIT_RE.match(title):
            tsv_arbeit_windows.append((start_dt, end_dt))

        parsed_events.append({
            "s_date": s_date,
            "s_time": f"{int(m_st.group(1)):02d}:{int(m_st.group(2)):02d}",
            "e_time": f"{int(m_et.group(1)):02d}:{int(m_et.group(2)):02d}",
            "start_dt": start_dt,
            "end_dt": end_dt,
            "title": title,
            "link": link,
        })

    standup_win = str(workday.get("standup_window") or "none")
    standup_start = standup_win.split("–")[0].split("-")[0].strip() if standup_win != "none" else ""

    def should_skip(ev: dict) -> bool:
        t = ev["title"]
        if pre_daily_enabled and STANDUP_RE.search(t):
            if standup_start and ev["s_time"] == standup_start:
                return True
            if ev["start_dt"].weekday() < 5 and "09:30" <= ev["s_time"] <= "10:30":
                return True
        if t.lower() in day_plan_titles:
            return True
        for rx in skip_regexes:
            if rx.search(t):
                return True
        return False

    wd_status = workday.get("status") or "unknown"
    wd_windows = parse_work_windows(str(workday.get("work_windows") or "none"), now_dt.date(), tz)

    def classify_scope(ev: dict) -> tuple[str, str]:
        if not work_enabled:
            return "personal", "work_disabled"
        if wd_status == "day_off":
            return "personal", "day_off"
        if wd_status == "workday":
            if wd_windows and not any(ws <= ev["start_dt"] < we for ws, we in wd_windows):
                return "personal", "outside_work_windows"
            if PERSONAL_MARKER_RE.search(ev["title"]):
                return "personal", "personal_marker"
            if WORK_MARKER_RE.search(ev["title"]) or WORK_MARKER_RE.search(ev["link"]):
                return "work", "work_marker"
            return "work", "inside_work_windows"
        if tsv_arbeit_windows:
            if not any(ws <= ev["start_dt"] < we for ws, we in tsv_arbeit_windows):
                return "personal", "outside_tsv_arbeit"
            if PERSONAL_MARKER_RE.search(ev["title"]):
                return "personal", "personal_marker"
            return "work", "inside_tsv_arbeit"
        return "unknown", "workday_unknown"

    seen = {}
    if os.path.isfile(seen_path):
        try:
            with open(seen_path, "r", encoding="utf-8") as fh:
                loaded = json.load(fh)
            if isinstance(loaded, dict):
                seen = {k: v for k, v in loaded.items() if isinstance(v, (int, float)) and (now_epoch - v) <= 72 * 3600}
        except Exception:
            seen = {}

    def make_key(ev: dict) -> str:
        norm = re.sub(r"\s+", " ", ev["title"].strip()).lower()
        digest = hashlib.sha256(norm.encode("utf-8")).hexdigest()[:12]
        return f"{ev['s_date']}|{ev['s_time']}|{digest}"

    selected = []
    manual_fallback = False
    for ev in parsed_events:
        diff = (ev["start_dt"] - now_dt).total_seconds()
        if min_secs <= diff <= max_secs and not should_skip(ev):
            key = make_key(ev)
            if not manual and key in seen:
                continue
            selected.append((ev, key, diff))

    if not selected and manual:
        future = [
            (ev, make_key(ev), (ev["start_dt"] - now_dt).total_seconds())
            for ev in parsed_events
            if ev["s_date"] == today_str and (ev["start_dt"] - now_dt).total_seconds() > 0 and not should_skip(ev)
        ]
        future.sort(key=lambda x: (x[0]["start_dt"], x[0]["title"]))
        if future:
            selected = [future[0]]
            manual_fallback = True

    selected.sort(key=lambda x: (x[0]["start_dt"], x[0]["title"]))

    if selected and not dry_run and not manual_fallback:
        for _ev, key, _diff in selected:
            seen[key] = int(now_epoch)
        write_json_atomic(seen_path, seen)

    out_meetings = []
    for ev, _key, diff in selected:
        scope, scope_reason = classify_scope(ev)
        out_meetings.append({
            "title": ev["title"],
            "start": ev["start_dt"].strftime("%Y-%m-%d %H:%M"),
            "end": ev["end_dt"].strftime("%Y-%m-%d %H:%M"),
            "starts_in_mins": max(0, int(round(diff / 60.0))),
            "scope": scope,
            "scope_reason": scope_reason,
            "link": ev["link"] or "none",
        })

    sys.stdout.write(json.dumps({"meetings": out_meetings}, ensure_ascii=False) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
