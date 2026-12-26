import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
import datetime as dt
import gzip
import html
import json
import os
import re
import urllib.parse
import urllib.request
from zoneinfo import ZoneInfo

TZ = ZoneInfo(os.environ.get("RADIO_TZ", "Europe/Berlin"))
UA = "hey-computer-proactive/1.0 (RadioSchedule)"
HTTP_TIMEOUT_SECS = 5
POOL_TIMEOUT_SECS = 9
MAX_TOTAL_CHARS = 2000
DAY_START_MINS = 7 * 60
DAY_END_MINS = 24 * 60
MIN_DURATION_MINS = 15

STATIONS = (
    {
        "id": "bytefm",
        "name": "ByteFM",
        "kind": "bytefm",
        "url_template": "https://www.byte.fm/programm/{date}/",
    },
    {
        "id": "dlf-kultur",
        "name": "DLF Kultur",
        "kind": "dlr",
        "url_template": "https://www.deutschlandfunkkultur.de/programm?drsearch:date={date}",
    },
    {
        "id": "dlf",
        "name": "DLF",
        "kind": "dlr",
        "url_template": "https://www.deutschlandfunk.de/programm?drsearch:date={date}",
    },
)

STATION_ALIASES = {
    "bytefm": "bytefm",
    "byte.fm": "bytefm",
    "byte-fm": "bytefm",
    "dlf-kultur": "dlf-kultur",
    "dlfkultur": "dlf-kultur",
    "dlf_kultur": "dlf-kultur",
    "kultur": "dlf-kultur",
    "deutschlandfunk-kultur": "dlf-kultur",
    "dlf": "dlf",
    "deutschlandfunk": "dlf",
    "dlf-info": "dlf",
}

FILLER_TITLE_PATTERNS = (
    re.compile(r"^(?:die\s+)?nachrichten(?:\b|$)", re.I),
    re.compile(r"^nachrichtenleicht\b", re.I),
    re.compile(r"^kakadu\b", re.I),
    re.compile(r"^(?:see)?wetter(?:\b|$)", re.I),
    re.compile(r"^verkehr(?:\b|$)", re.I),
    re.compile(r"^(?:internationale\s+)?presseschau(?:\b|$)", re.I),
    re.compile(r"^kalenderblatt(?:\b|$)", re.I),
    re.compile(r"^freiheitsglocke(?:\b|$)", re.I),
    re.compile(r"^national-\s*und\s*europahymne(?:\b|$)", re.I),
    re.compile(r"^morgenandacht(?:\b|$)", re.I),
    re.compile(r"^am\s+sonntagmorgen(?:\b|$)", re.I),
    re.compile(r"^gottesdienst(?:\b|$)", re.I),
    re.compile(r"^feiertag(?:\b|$)", re.I),
    re.compile(r"^sonntagsrätsel(?:\b|$)", re.I),
    re.compile(r"^spätausgabe(?:\b|$)", re.I),
    re.compile(r"^studio\s+9\s+kompakt(?:\b|$)", re.I),
    re.compile(r"^im\s+dialog\s+kompakt(?:\b|$)", re.I),
    re.compile(r"^deutschlandfunk\s+radionacht(?:\b|$)", re.I),
    re.compile(r"nachtprogramm", re.I),
)

ROUTINE_NEWS_PATTERNS = (
    re.compile(r"^informationen\s+am\s+(?:morgen|mittag|abend)$", re.I),
    re.compile(r"^studio\s+9$", re.I),
    re.compile(r"^der\s+tag$", re.I),
    re.compile(r"^sport$", re.I),
)

CURATED_BOOST_PATTERNS = (
    re.compile(
        r"\b(?:feature|hörspiel|kriminalhörspiel|essay|diskurs|sein\s+und\s+streit|"
        r"interpretationen|in\s+concert|konzert|literatur|lesart|kompressor|reportage|"
        r"plus\s+eins|weltzeit|zeitfragen|hintergrund|wissenschaft|ki\s+verstehen|"
        r"köpfe|zur\s+person|gesichter\s+europas|interview\s+der\s+woche|"
        r"der\s+rest\s+ist\s+geschichte|kulturpodcast|im\s+gespräch|fazit|"
        r"der\s+tag\s+mit|neuland|klassik|special)\b",
        re.I,
    ),
)

SUMMARY_BOOST_PATTERN = re.compile(
    r"\b(?:zu\s+gast|special|live\s+session|album\s+der\s+woche|alben\s+der\s+woche|interview|buchkritik|aufzeichnung)\b",
    re.I,
)

HIGHLIGHT_TOPIC_PATTERN = re.compile(
    r"\b(?:elbphilharmonie|fc\s+st\.\s*pauli|künstliche\s+intelligenz|"
    r"ki\s+verstehen|zeit-?forum\s+wissenschaft|netzpolitik|open\s+source|"
    r"alben\s+der\s+woche|live\s+session)\b",
    re.I,
)

NEWS_INTERESTS_LINE_RE = re.compile(
    r"^\s*(?:[-*]\s*)?(?:\*\*)?news\s+(?:interests|topics|boost)(?:\*\*)?\s*:\s*(.+)$",
    re.IGNORECASE,
)


def load_interest_patterns():
    """Load optional personal region/topic keywords from memory files (zero hardcoding)."""
    terms = []
    seen = set()
    mem_env = os.environ.get("RADIO_INTEREST_MEMORY_FILES")
    if mem_env is None:
        state_root = os.environ.get("HEY_COMPUTER_STATE_DIR") or os.path.join(
            os.environ.get("XDG_STATE_HOME", os.path.expanduser("~/.local/state")),
            "hey-computer",
        )
        paths = [os.path.join(state_root, "memory.md")]
    else:
        paths = [p.strip() for p in mem_env.split(":") if p.strip()]

    for path in paths:
        if not os.path.isfile(path):
            continue
        try:
            with open(path, "r", encoding="utf-8", errors="ignore") as fh:
                for line in fh:
                    m = NEWS_INTERESTS_LINE_RE.match(line.strip())
                    if not m:
                        continue
                    for part in re.split(r"[,;/|]+", m.group(1)):
                        cleaned = re.sub(r"[*_`\"']", "", part).strip()
                        low = cleaned.lower()
                        if len(low) >= 3 and low not in seen:
                            seen.add(low)
                            terms.append(cleaned)
        except OSError:
            continue

    return [re.compile(r"(?<!\w)" + re.escape(t), re.IGNORECASE) for t in terms]


DLR_CREDITS_PREFIXES = (
    "moderation:",
    "am mikrofon:",
    "regie:",
    "mit:",
    "ton und technik:",
    "ton:",
    "redaktion:",
    "produktion:",
    "regieassistenz:",
    "dramaturgie:",
    "übersetzung",
    "länge:",
    "aufzeichnung vom",
    "live aus",
    "(wdh.",
    "wdh.",
    "deutschlandradio kultur ",
    "deutschlandfunk ",
)

DLR_GENERIC_TAGLINES = {
    "das literaturmagazin",
    "das philosophiemagazin",
    "das popkulturmagazin",
    "das sportmagazin",
    "das musikmagazin am vormittag",
    "das musikmagazin am nachmittag",
    "kultur vom tage",
    "themen des tages",
    "politik und soziales - magazin",
    "der geschichtspodcast",
    "berichte, interviews, reportagen",
    "aktuelles aus kultur und zeitgeschehen",
    "kultur und politik am morgen",
    "kultur und politik am abend",
}


def clean_text(raw, max_len=None):
    if not raw:
        return ""
    txt = re.sub(r"<[^>]+>", " ", raw)
    txt = html.unescape(txt)
    txt = txt.replace("\u200c", "").replace("\u200b", "").replace("\ufeff", "").replace("\xa0", " ")
    txt = re.sub(r"[\r\n\t]+", " ", txt)
    txt = re.sub(r"\s+", " ", txt).strip()
    if max_len and len(txt) > max_len:
        return txt[: max_len - 1].rstrip(" ,;:-–—") + "…"
    return txt


def hm_to_mins(hm):
    m = re.match(r"^(\d{1,2}):(\d{2})$", (hm or "").strip())
    if not m:
        return None
    h, mn = int(m.group(1)), int(m.group(2))
    if not (0 <= h <= 24 and 0 <= mn < 60):
        return None
    return h * 60 + mn


def mins_to_hm(total_mins):
    total_mins = total_mins % (24 * 60)
    return f"{total_mins // 60:02d}:{total_mins % 60:02d}"


def duration_mins(start_mins, end_mins):
    if start_mins is None or end_mins is None:
        return None
    diff = end_mins - start_mins
    if diff <= 0:
        diff += 24 * 60
    return diff


def fetch_html(url, timeout=HTTP_TIMEOUT_SECS):
    req = urllib.request.Request(
        url,
        headers={
            "User-Agent": UA,
            "Accept": "text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.8",
            "Accept-Encoding": "gzip",
        },
    )
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        raw = resp.read(3 * 1024 * 1024)
        enc = (resp.headers.get("Content-Encoding") or "").lower()
        if "gzip" in enc:
            raw = gzip.decompress(raw)
        charset = resp.headers.get_content_charset() or "utf-8"
        return raw.decode(charset, errors="replace")


def parse_bytefm_html(doc, target_date):
    blocks = re.split(r'(?=<div\b[^>]*class="[^"]*\bpure-g\b[^"]*\bg-sl\b)', doc)
    raw_slots = []
    for block in blocks[1:]:
        if "program-info-col-time-channel" not in block:
            continue
        time_m = re.search(r"<div\s+class=['\"]broadcasts-title['\"]>(.*?)</div>", block, re.S)
        title_m = re.search(r"<span\s+class=['\"]broadcasts-title['\"]>(.*?)</span>", block, re.S)
        if not time_m or not title_m:
            continue
        time_txt = clean_text(time_m.group(1))
        tm = re.search(r"(\d{1,2})(?::(\d{2}))?\s*Uhr", time_txt, re.I)
        if not tm:
            continue
        hour = int(tm.group(1))
        minute = int(tm.group(2) or "0")
        start_mins = hour * 60 + minute

        title = clean_text(title_m.group(1), max_len=90)
        if not title:
            continue

        href_m = re.search(r"<a\s+href=['\"]([^'\"]+)['\"]", block)
        url = urllib.parse.urljoin("https://www.byte.fm", html.unescape(href_m.group(1))) if href_m else ""

        sub_m = re.search(r"<span\s+class=['\"]broadcasts-inline-subtitle['\"]>(.*?)</span>", block, re.S)
        mod_m = re.search(r"<span\s+class=['\"]broadcasts-inline-moderator['\"]>(.*?)</span>", block, re.S)
        ep_m = re.search(r"<span\s+class=['\"]show-inline-subtitle['\"]>(.*?)</span>", block, re.S)

        sub = clean_text(sub_m.group(1)) if sub_m else ""
        mod = clean_text(mod_m.group(1)) if mod_m else ""
        ep = clean_text(ep_m.group(1)) if ep_m else ""
        ep = re.sub(r"^[–—-]\s*", "", ep).strip()

        host_parts = [p for p in (sub, mod) if p]
        host = ", ".join(host_parts)
        if host and ep:
            # Prefer moderator name if both tagline and moderator are present alongside episode
            lead = mod if (sub and mod) else host
            summary = clean_text(f"{lead}: {ep}", max_len=95)
        elif ep:
            summary = clean_text(ep, max_len=95)
        else:
            summary = clean_text(host, max_len=95)

        raw_slots.append({
            "start_mins": start_mins,
            "title": title,
            "summary": summary,
            "has_episode_topic": bool(ep),
            "is_rerun": False,
            "url": url,
        })

    shows = []
    crossed_midnight = False
    prev_start = -1
    for i, slot in enumerate(raw_slots):
        start_mins = slot["start_mins"]
        if prev_start >= 0 and start_mins < prev_start:
            crossed_midnight = True
        prev_start = start_mins

        if i + 1 < len(raw_slots):
            end_mins = raw_slots[i + 1]["start_mins"]
        else:
            end_mins = (start_mins + 60) % (24 * 60)

        if crossed_midnight:
            continue

        shows.append({
            "station_id": "bytefm",
            "station": "ByteFM",
            "date": target_date,
            "start_mins": start_mins,
            "end_mins": end_mins,
            "start": mins_to_hm(start_mins),
            "end": mins_to_hm(end_mins),
            "duration_mins": duration_mins(start_mins, end_mins),
            "title": slot["title"],
            "summary": slot["summary"],
            "has_episode_topic": slot["has_episode_topic"],
            "is_rerun": slot["is_rerun"],
            "url": slot["url"],
        })
    return shows


def extract_dlr_summary(short_text, press_text, series_desc, title=""):
    is_rerun = bool(re.search(r"\bwdh\.|\bwiederholung\b", short_text or "", re.I))
    lines = []
    fallback_lines = []
    for raw_line in (short_text or "").splitlines():
        line = clean_text(raw_line)
        if not line:
            continue
        low = line.lower()
        if "@" in line or re.match(r"^0\d[\d\s/-]{6,}$", line):
            continue
        if any(low.startswith(pref) for pref in DLR_CREDITS_PREFIXES):
            if low.startswith(("moderation:", "am mikrofon:")):
                fallback_lines.append(line)
            continue
        if re.match(r"^von\s+\S+", low) and lines:
            continue
        if re.match(r"^gespräch\s+mit\s+\S+", low) and lines:
            continue
        lines.append(line)

    # Drop leading generic show tagline or self-titled intro if more specific episode lines exist
    title_low = (title or "").strip().lower()
    while len(lines) > 1:
        first_low = lines[0].lower()
        is_self_intro = bool(
            title_low
            and (
                first_low == title_low
                or first_low.startswith(title_low + " -")
                or first_low.startswith(title_low + ":")
                or first_low.startswith(title_low + " –")
            )
        )
        if first_low in DLR_GENERIC_TAGLINES or is_self_intro:
            lines = lines[1:]
        else:
            break

    if lines:
        selected = lines[0]
        if len(lines) > 1 and len(selected) < 50:
            second = lines[1].lstrip("-–— ")
            if second and second.lower() not in DLR_GENERIC_TAGLINES:
                selected = f"{selected} — {second}"
        return clean_text(selected, max_len=95), True, is_rerun

    if press_text:
        p_clean = clean_text(press_text)
        if p_clean:
            first_sent = re.split(r"(?<=[.!?])\s+", p_clean, maxsplit=1)[0]
            return clean_text(first_sent, max_len=95), True, is_rerun

    if fallback_lines:
        return clean_text(fallback_lines[0], max_len=95), False, is_rerun

    if series_desc:
        s_clean = clean_text(series_desc)
        if s_clean:
            first_sent = re.split(r"(?<=[.!?])\s+", s_clean, maxsplit=1)[0]
            return clean_text(first_sent, max_len=90), False, is_rerun

    return "", False, is_rerun


def parse_dlr_iso_hm(raw_iso):
    if not raw_iso:
        return None, None
    try:
        parsed = dt.datetime.fromisoformat(raw_iso.replace("Z", "+00:00"))
        if parsed.tzinfo is not None:
            parsed = parsed.astimezone(TZ)
        return parsed.date().isoformat(), parsed.hour * 60 + parsed.minute
    except Exception:
        m = re.search(r"(\d{4}-\d{2}-\d{2})T(\d{2}):(\d{2})", raw_iso)
        if m:
            return m.group(1), int(m.group(2)) * 60 + int(m.group(3))
        return None, None


def parse_dlr_html(doc, station_id, station_name, target_date):
    queries = re.findall(
        r'<script\b[^>]*class="[^"]*\bjs-client-queries\b[^"]*"[^>]*data-json="([^"]+)"',
        doc,
    )
    series_map = {}
    broadcasts = []
    for raw_q in queries:
        try:
            obj = json.loads(html.unescape(raw_q))
        except Exception:
            continue
        val = obj.get("value")
        if not isinstance(val, dict):
            continue
        tname = val.get("__typename")
        if tname == "Series":
            for key in (val.get("sophoraExternalId"), val.get("sophoraId")):
                if key:
                    series_map[key] = val
        elif tname == "BroadcastLines":
            broadcasts.append(val)

    shows = []
    seen_keys = set()
    for b in broadcasts:
        title = clean_text(b.get("title") or "", max_len=90)
        if not title:
            continue
        start_date, start_mins = parse_dlr_iso_hm(b.get("startDateRaw") or "")
        _, end_mins = parse_dlr_iso_hm(b.get("endDateRaw") or "")
        if start_mins is None:
            start_mins = hm_to_mins(b.get("startTime") or "")
        if start_mins is None:
            continue
        if start_date and start_date != target_date:
            continue

        dedupe_key = (start_mins, title.lower())
        if dedupe_key in seen_keys:
            continue
        seen_keys.add(dedupe_key)

        s_obj = series_map.get(b.get("series") or "") or {}
        url = ""
        if s_obj and not s_obj.get("isLinkDisabled"):
            candidate = (s_obj.get("path") or "").strip()
            if candidate.startswith("https://"):
                url = candidate

        summary, has_topic, is_rerun = extract_dlr_summary(
            b.get("shortText") or "",
            b.get("pressText") or "",
            s_obj.get("description") or "",
            title=title,
        )
        shows.append({
            "station_id": station_id,
            "station": station_name,
            "date": target_date,
            "start_mins": start_mins,
            "end_mins": end_mins,
            "start": mins_to_hm(start_mins),
            "end": mins_to_hm(end_mins) if end_mins is not None else "",
            "duration_mins": duration_mins(start_mins, end_mins),
            "title": title,
            "summary": summary,
            "has_episode_topic": has_topic,
            "is_rerun": is_rerun,
            "url": url,
        })

    if shows:
        return shows

    # Fallback HTML parser if js-client-queries structure ever changes
    matches = list(re.finditer(r'<section\b[^>]*class="[^"]*\bb-schedule-item\b[^"]*"[^>]*>', doc, re.I))
    for i, m in enumerate(matches):
        chunk_end = matches[i + 1].start() if i + 1 < len(matches) else len(doc)
        chunk = doc[m.start():chunk_end]
        tm = re.search(r"(\d{2}:\d{2})(?:<!--.*?-->)?\s*Uhr", chunk, re.S)
        hm = re.search(r'<h3\b[^>]*class="[^"]*schedule-item-heading-title[^"]*"[^>]*>(.*?)</h3>', chunk, re.S)
        if not tm or not hm:
            continue
        start_mins = hm_to_mins(tm.group(1))
        title = clean_text(hm.group(1), max_len=90)
        if start_mins is None or not title:
            continue
        href_m = re.search(r'<a\b[^>]*href="(https://[^"]+)"[^>]*class="[^"]*b-schedule-item-heading', chunk)
        url = html.unescape(href_m.group(1)) if href_m else ""
        shows.append({
            "station_id": station_id,
            "station": station_name,
            "date": target_date,
            "start_mins": start_mins,
            "end_mins": None,
            "start": mins_to_hm(start_mins),
            "end": "",
            "duration_mins": None,
            "title": title,
            "summary": "",
            "has_episode_topic": False,
            "is_rerun": False,
            "url": url,
        })
    return shows


def is_filler_show(show):
    start_mins = show.get("start_mins")
    if start_mins is None or start_mins < DAY_START_MINS or start_mins >= DAY_END_MINS:
        return True
    dur = show.get("duration_mins")
    if dur is not None and dur < MIN_DURATION_MINS:
        return True
    title = (show.get("title") or "").strip()
    if not title:
        return True
    return any(pat.search(title) for pat in FILLER_TITLE_PATTERNS)


def score_show(show):
    score = 0
    title = show.get("title") or ""
    summary = show.get("summary") or ""
    if show.get("has_episode_topic"):
        score += 4
    if summary:
        score += 1
        if SUMMARY_BOOST_PATTERN.search(summary):
            score += 2
    if any(pat.search(title) for pat in CURATED_BOOST_PATTERNS):
        score += 3
    if any(pat.search(title) for pat in ROUTINE_NEWS_PATTERNS):
        score -= 4
    if show.get("is_rerun"):
        score -= 1
    dur = show.get("duration_mins") or 0
    if dur >= 45:
        score += 1
    # Slight boost for prime evening listening (18:00-22:30)
    st = show.get("start_mins") or 0
    if 18 * 60 <= st <= 22 * 60 + 30:
        score += 1
    return score


def format_line(show):
    time_span = f"{show['start']}–{show['end']}" if show.get("end") else show["start"]
    base = f"- [{show['station']} | {time_span}] {show['title']}"
    if show.get("summary"):
        base += f" — {show['summary']}"
    if show.get("url"):
        base += f" | {show['url']}"
    return base


def is_standout_highlight(show, interest_patterns=None):
    """Strict gate for Morning Brief: emit at most 1 genuinely notable show (~2-3x/week)."""
    if is_filler_show(show) or show.get("is_rerun"):
        return False
    if not show.get("has_episode_topic"):
        return False
    title = (show.get("title") or "").strip()
    summary = (show.get("summary") or "").strip()
    if not summary:
        return False
    # ByteFM morning/midday slots are almost always repeats of prior evening broadcasts
    if show.get("station_id") == "bytefm" and (show.get("start_mins") or 0) < 18 * 60:
        return False
    haystack = f"{title} {summary}"

    # Personal memory hook (e.g. Finland/Mikkeli) always clears the bar
    if interest_patterns and any(p.search(haystack) for p in interest_patterns):
        return True
    # Explicit AI/tech/science-forum, Elbphilharmonie, or evening ByteFM special
    if HIGHLIGHT_TOPIC_PATTERN.search(haystack):
        return True
    return False


def select_highlight_show(shows_by_station, station_order, interest_patterns=None):
    candidates = []
    for sid in station_order:
        for show in shows_by_station.get(sid, []):
            if not is_standout_highlight(show, interest_patterns=interest_patterns):
                continue
            haystack = f"{show.get('title') or ''} {show.get('summary') or ''}"
            prio = 3 if (interest_patterns and any(p.search(haystack) for p in interest_patterns)) else 0
            bytefm_bonus = 1 if show.get("station_id") == "bytefm" else 0
            candidates.append((score_show(show) + prio + bytefm_bonus, show))
    if not candidates:
        return []
    candidates.sort(key=lambda row: (-row[0], row[1]["start_mins"]))
    return [candidates[0][1]]


def select_balanced_shows(shows_by_station, station_order, max_chars=MAX_TOTAL_CHARS, topic_only=False):
    ranked_queues = {}
    for sid in station_order:
        filtered = [s for s in shows_by_station.get(sid, []) if not is_filler_show(s)]
        if topic_only:
            filtered = [s for s in filtered if s.get("has_episode_topic") and (s.get("summary") or "").strip()]
        # Pick top-scored shows while spreading across morning/midday/evening buckets
        ranked = sorted(filtered, key=lambda s: (-score_show(s), s["start_mins"]))
        ranked_queues[sid] = ranked

    selected = []
    total_chars = 0
    # Round-robin across active stations so all stations get fair representation within budget
    while True:
        progressed = False
        for sid in station_order:
            queue = ranked_queues.get(sid) or []
            while queue:
                candidate = queue.pop(0)
                line = format_line(candidate)
                if total_chars + len(line) + 1 <= max_chars or not selected:
                    selected.append(candidate)
                    total_chars += len(line) + 1
                    progressed = True
                    break
        if not progressed:
            break

    order_index = {sid: idx for idx, sid in enumerate(station_order)}
    selected.sort(key=lambda s: (order_index.get(s["station_id"], 99), s["start_mins"]))
    return selected


def fetch_station(station, target_date, timeout=HTTP_TIMEOUT_SECS):
    url = station["url_template"].format(date=target_date)
    doc = fetch_html(url, timeout=timeout)
    if station["kind"] == "bytefm":
        shows = parse_bytefm_html(doc, target_date)
    else:
        shows = parse_dlr_html(doc, station["id"], station["name"], target_date)
    return shows


def fetch_all_stations(stations, target_date, timeout=HTTP_TIMEOUT_SECS):
    shows_by_station = {s["id"]: [] for s in stations}
    station_status = {s["id"]: "error" for s in stations}

    if not stations:
        return shows_by_station, station_status

    pool = ThreadPoolExecutor(max_workers=min(3, len(stations)))
    try:
        futs = {pool.submit(fetch_station, s, target_date, timeout): s for s in stations}
        try:
            for fut in as_completed(futs, timeout=POOL_TIMEOUT_SECS):
                st = futs[fut]
                try:
                    shows_by_station[st["id"]] = fut.result()
                    station_status[st["id"]] = "ok"
                except Exception:
                    station_status[st["id"]] = "error"
        except Exception:
            for fut, st in futs.items():
                if fut.done() and not fut.cancelled():
                    try:
                        shows_by_station[st["id"]] = fut.result()
                        station_status[st["id"]] = "ok"
                    except Exception:
                        station_status[st["id"]] = "error"
                else:
                    fut.cancel()
    finally:
        pool.shutdown(wait=False, cancel_futures=True)
    return shows_by_station, station_status


def resolve_stations(station_args):
    if not station_args:
        return list(STATIONS)
    wanted = []
    for raw in station_args:
        for part in raw.split(","):
            key = part.strip().lower()
            if not key:
                continue
            sid = STATION_ALIASES.get(key)
            if not sid:
                valid = ", ".join(s["id"] for s in STATIONS)
                raise ValueError(f"Unknown station {part!r}; valid stations: {valid}")
            if sid not in wanted:
                wanted.append(sid)
    by_id = {s["id"]: s for s in STATIONS}
    return [by_id[sid] for sid in wanted]


def build_result(
    target_date,
    stations,
    shows_by_station,
    station_status,
    max_chars=MAX_TOTAL_CHARS,
    topic_only=False,
    highlight_only=False,
    interest_patterns=None,
):
    station_order = [s["id"] for s in stations]
    any_ok = any(station_status.get(sid) == "ok" for sid in station_order)
    if highlight_only:
        selected = select_highlight_show(
            shows_by_station,
            station_order,
            interest_patterns=interest_patterns,
        )
    else:
        selected = select_balanced_shows(
            shows_by_station,
            station_order,
            max_chars=max_chars,
            topic_only=topic_only,
        )

    if not any_ok:
        status = "unavailable"
    elif selected:
        status = "ok"
    else:
        status = "empty"

    return {
        "radio_date": target_date,
        "radio_status": status,
        "radio_stations": {s["id"]: station_status.get(s["id"], "error") for s in stations},
        "radio_schedule_items": [
            {
                "station_id": s["station_id"],
                "station": s["station"],
                "start": s["start"],
                "end": s["end"],
                "title": s["title"],
                "summary": s["summary"],
                "url": s["url"],
            }
            for s in selected
        ],
    }


def main():
    ap = argparse.ArgumentParser(description="Fetch today's curated radio schedule for ByteFM, DLF Kultur, and DLF.")
    ap.add_argument("--date", help="Target YYYY-MM-DD (defaults to today in Europe/Berlin)")
    ap.add_argument(
        "--station",
        action="append",
        help="Optional station filter (bytefm, dlf-kultur, dlf); repeatable or comma-separated",
    )
    ap.add_argument("--max-chars", type=int, default=MAX_TOTAL_CHARS, help="Character budget for schedule lines")
    ap.add_argument(
        "--topic-only",
        action="store_true",
        help="Include only shows with an explicit episode topic/summary (skip generic host/series slots)",
    )
    ap.add_argument(
        "--highlight-only",
        action="store_true",
        help="Emit at most 1 genuinely standout show (or empty on ordinary days)",
    )
    ap.add_argument("--json", action="store_true", help="Emit JSON output")
    args = ap.parse_args()

    target_date = args.date or dt.datetime.now(TZ).date().isoformat()
    dt.date.fromisoformat(target_date)
    stations = resolve_stations(args.station)
    interest_patterns = load_interest_patterns() if args.highlight_only else []

    shows_by_station, station_status = fetch_all_stations(stations, target_date)
    result = build_result(
        target_date,
        stations,
        shows_by_station,
        station_status,
        max_chars=args.max_chars,
        topic_only=args.topic_only,
        highlight_only=args.highlight_only,
        interest_patterns=interest_patterns,
    )

    if args.json:
        print(json.dumps(result, ensure_ascii=False, indent=2))
        return

    station_summary = ", ".join(f"{s['name']} ({result['radio_stations'][s['id']]})" for s in stations)
    print(f"radio_date: {result['radio_date']}")
    print(f"radio_status: {result['radio_status']}")
    print(f"radio_stations: {station_summary}")
    lines = [format_line(it) for it in result["radio_schedule_items"]]
    print("radio_schedule_items:" if lines else "radio_schedule_items: none")
    for line in lines:
        print(line)


if __name__ == "__main__":
    main()
