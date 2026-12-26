import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
import datetime as dt
import email.utils
import html
import json
import os
import re
import sqlite3
import subprocess
import tempfile
import time
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
from zoneinfo import ZoneInfo

TZ = ZoneInfo(os.environ.get("NEWSBOAT_TZ", "Europe/Berlin"))
XDG_CONFIG_HOME = os.environ.get("XDG_CONFIG_HOME", os.path.expanduser("~/.config"))
XDG_DATA_HOME = os.environ.get("XDG_DATA_HOME", os.path.expanduser("~/.local/share"))
XDG_STATE_HOME = os.environ.get("XDG_STATE_HOME", os.path.expanduser("~/.local/state"))
URLS_FILE = os.environ.get("NEWSBOAT_URLS_FILE", os.path.join(XDG_CONFIG_HOME, "newsboat", "urls"))
CACHE_FILE = os.environ.get("NEWSBOAT_CACHE_FILE", os.path.join(XDG_DATA_HOME, "newsboat", "cache.db"))
SEEN_FILE = os.environ.get(
    "NEWS_SEEN_FILE",
    os.path.join(XDG_STATE_HOME, "hey-computer", "proactive", "news-seen.json"),
)
NEWSBOAT_CTL_BIN = os.environ.get("NEWSBOAT_CTL_BIN", "")
DEFAULT_NDR_URL = "https://www.ndr.de/nachrichten/hamburg/index~rss2.xml"
UA = "hey-computer-proactive/1.0 (NewsCollector)"

BLOCKED_PATH_PARTS = (
    "/fernsehen/sendungen/",
    "/video/",
    "/episode/",
    "/903/",
    "/podcast/",
    "/podcasts/",
    "/sendung/",
    "youtube.com/shorts/",
    "/audio/",
    "/videos/",
    "/album-of-the-day/",
    "/crosswords/",
    "/puzzles/",
    "/live/",
    "/briefing/",
)
PAYWALL_DOMAINS = (
    "zeit.de",
    "abendblatt.de",
    "spiegel.de",
    "sueddeutsche.de",
    "krautreporter.de",
    "spektrum.de",
    "mopo.de",
    "newyorker.com",
    "ft.com",
)
WEEKEND_TAGS = {"weekend", "longread", "music-reads"}
SECOND_LEVEL_TLDS = {"co", "com", "org", "net", "gov", "ac"}
NEWS_INTERESTS_LINE_RE = re.compile(
    r"^\s*(?:[-*]\s*)?(?:\*\*)?news\s+(?:interests|topics|boost)(?:\*\*)?\s*:\s*(.+)$",
    re.IGNORECASE,
)
TRACKING_QS = {
    "utm_source",
    "utm_medium",
    "utm_campaign",
    "utm_term",
    "utm_content",
    "fbclid",
    "gclid",
    "ref",
}


def tokenize_urls_line(line):
    tokens = []
    i, n = 0, len(line)
    while i < n:
        while i < n and line[i] in (" ", "\t"):
            i += 1
        if i >= n:
            break
        if line[i] == '"':
            i += 1
            buf = []
            while i < n:
                ch = line[i]
                if ch == "\\" and i + 1 < n and line[i + 1] in ('"', "\\"):
                    buf.append(line[i + 1])
                    i += 2
                    continue
                if ch == '"':
                    i += 1
                    break
                buf.append(ch)
                i += 1
            tokens.append("".join(buf))
        else:
            s = i
            while i < n and line[i] not in (" ", "\t"):
                i += 1
            tokens.append(line[s:i])
    return tokens


def parse_feeds():
    feeds = []
    if os.path.exists(URLS_FILE):
        with open(URLS_FILE, "r", encoding="utf-8") as f:
            for raw in f.read().splitlines():
                st = raw.strip()
                if not st or st.startswith("#"):
                    continue
                toks = tokenize_urls_line(raw)
                if not toks or toks[0].startswith("query:"):
                    continue
                url = toks[0]
                title = None
                tags = []
                for tok in toks[1:]:
                    if tok.startswith("~") and title is None:
                        title = tok[1:]
                    else:
                        tags.append(tok.lower())
                feeds.append({"url": url, "title": title or url, "tags": set(tags)})
    if not any("hamburg" in f["tags"] for f in feeds):
        feeds.insert(0, {"url": DEFAULT_NDR_URL, "title": "NDR Hamburg", "tags": {"hamburg", "news"}})
    return feeds


def strip_text(raw, max_len=160):
    if not raw:
        return ""
    txt = re.sub(r"<[^>]+>", " ", raw)
    txt = html.unescape(txt)
    txt = re.sub(r"[\r\n\t]+", " ", txt)
    txt = re.sub(r"\s+", " ", txt).strip()
    if len(txt) > max_len:
        return txt[: max_len - 1].rstrip() + "…"
    return txt


def canonical_url(url):
    p = urllib.parse.urlsplit((url or "").strip())
    qs = [(k, v) for k, v in urllib.parse.parse_qsl(p.query, keep_blank_values=True) if k.lower() not in TRACKING_QS]
    query = urllib.parse.urlencode(qs)
    path = p.path or ""
    if path != "/" and path.endswith("/"):
        path = path.rstrip("/")
    return urllib.parse.urlunsplit((p.scheme.lower(), p.netloc.lower(), path, query, ""))


def url_slug_key(url):
    p = urllib.parse.urlsplit((url or "").strip())
    path = p.path.rstrip("/").lower()
    path = re.sub(r",[^/,]+-\d+\.html$", "", path)
    path = re.sub(r"-\d+$", "", path)
    return (p.netloc.lower(), path)


def title_tokens(title):
    words = re.findall(r"[0-9a-zA-ZäöüÄÖÜß]{3,}", (title or "").lower())
    stop = {"der", "die", "das", "und", "mit", "für", "von", "auf", "zur", "zum", "the", "and", "for", "with", "hamburg", "hamburger"}
    return {w for w in words if w not in stop}


def is_blocked_url(url, tags):
    if "audio" in tags or "video" in tags:
        return False
    low = (url or "").lower()
    return any(part in low for part in BLOCKED_PATH_PARTS)


def feed_outlet_key(feed_url, tags=None):
    if tags and "nyt" in tags:
        return "nytimes.com"
    host = urllib.parse.urlsplit((feed_url or "").strip()).netloc.lower()
    host = host.split(":", 1)[0].rstrip(".")
    if not host:
        return (feed_url or "").strip().lower()
    parts = host.split(".")
    if len(parts) >= 3 and parts[-2] in SECOND_LEVEL_TLDS and len(parts[-1]) == 2:
        return ".".join(parts[-3:])
    if len(parts) >= 2:
        return ".".join(parts[-2:])
    return host


def is_paywall(url, tags):
    if "free" in tags or "subscribed" in tags:
        return False
    if "paywall" in tags:
        return True
    host = urllib.parse.urlsplit((url or "").lower()).netloc
    return any(host == d or host.endswith("." + d) for d in PAYWALL_DOMAINS)


def load_seen(target_date):
    seen = {}
    if os.path.exists(SEEN_FILE):
        try:
            with open(SEEN_FILE, "r", encoding="utf-8") as f:
                data = json.load(f)
            if isinstance(data, dict) and isinstance(data.get("urls"), dict):
                seen = {str(k): str(v) for k, v in data["urls"].items()}
        except Exception:
            pass
    cutoff = (dt.date.fromisoformat(target_date) - dt.timedelta(days=21)).isoformat()
    return {k: v for k, v in seen.items() if v >= cutoff}


def save_seen(seen):
    parent = os.path.dirname(os.path.abspath(SEEN_FILE))
    os.makedirs(parent, mode=0o700, exist_ok=True)
    fd, tmp_path = tempfile.mkstemp(prefix=".news-seen.", dir=parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump({"version": 1, "urls": seen}, f, ensure_ascii=False, indent=2)
            f.write("\n")
            f.flush()
            os.fsync(f.fileno())
        os.chmod(tmp_path, 0o600)
        os.replace(tmp_path, SEEN_FILE)
    except Exception:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)
        raise


def maybe_refresh_cache(force_refresh=False, cached_only=False):
    if cached_only or not NEWSBOAT_CTL_BIN or not os.path.exists(NEWSBOAT_CTL_BIN):
        return
    stale = force_refresh or not os.path.exists(CACHE_FILE)
    if not stale:
        try:
            stale = (time.time() - os.path.getmtime(CACHE_FILE)) > 2700
        except OSError:
            stale = True
    if stale:
        try:
            subprocess.run([NEWSBOAT_CTL_BIN, "reload", "--timeout", "15"], capture_output=True, text=True, timeout=16)
        except Exception:
            pass


def query_cache_items(feed_urls):
    if not feed_urls or not os.path.exists(CACHE_FILE):
        return None
    try:
        uri = f"file:{urllib.parse.quote(os.path.abspath(CACHE_FILE))}?mode=ro"
        conn = sqlite3.connect(uri, uri=True, timeout=3.0)
        conn.row_factory = sqlite3.Row
        ph = ",".join("?" for _ in feed_urls)
        rows = conn.execute(
            f"""
            SELECT i.title, i.url, i.feedurl, i.pubDate, i.content, f.title AS db_feed_title
            FROM rss_item i
            LEFT JOIN rss_feed f ON i.feedurl = f.rssurl
            WHERE i.deleted = 0 AND i.feedurl IN ({ph})
            ORDER BY i.pubDate DESC, i.id DESC
            """,
            list(feed_urls),
        ).fetchall()
        conn.close()
        out = []
        for r in rows:
            out.append({
                "title": r["title"] or "",
                "url": r["url"] or "",
                "feed_url": r["feedurl"] or "",
                "feed_title": r["db_feed_title"] or r["feedurl"] or "",
                "pub_ts": int(r["pubDate"] or 0),
                "snippet_raw": r["content"] or "",
            })
        return out
    except Exception:
        return None


def parse_rss_ts(raw_date):
    if not raw_date:
        return 0
    s = raw_date.strip()
    try:
        parsed = email.utils.parsedate_to_datetime(s)
        if parsed is not None:
            if parsed.tzinfo is None:
                parsed = parsed.replace(tzinfo=dt.timezone.utc)
            return int(parsed.timestamp())
    except Exception:
        pass
    try:
        parsed = dt.datetime.fromisoformat(s.replace("Z", "+00:00"))
        if parsed.tzinfo is None:
            parsed = parsed.replace(tzinfo=dt.timezone.utc)
        return int(parsed.timestamp())
    except Exception:
        return 0


def fetch_single_rss(feed):
    req = urllib.request.Request(feed["url"], headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=4) as resp:
        raw = resp.read(1024 * 1024)
        text = raw.decode(resp.headers.get_content_charset() or "utf-8", errors="replace")
    root = ET.fromstring(text.lstrip("\ufeff \t\r\n"))
    tag = root.tag.split("}")[-1].lower()
    items = []
    if tag == "rss":
        ch = root.find("channel")
        if ch is None:
            return items
        for el in ch.findall("item"):
            title = (el.findtext("title") or "").strip()
            link = (el.findtext("link") or "").strip()
            pub = (el.findtext("pubDate") or "").strip()
            desc = (el.findtext("description") or "").strip()
            if title and link:
                items.append({
                    "title": title,
                    "url": link,
                    "feed_url": feed["url"],
                    "feed_title": feed["title"],
                    "pub_ts": parse_rss_ts(pub),
                    "snippet_raw": desc,
                })
    elif tag == "feed":
        for el in root:
            if el.tag.split("}")[-1].lower() != "entry":
                continue
            title, link, pub, desc = "", "", "", ""
            for child in el:
                ct = child.tag.split("}")[-1].lower()
                if ct == "title":
                    title = (child.text or "").strip()
                elif ct == "link":
                    href = child.attrib.get("href", "").strip()
                    rel = child.attrib.get("rel", "alternate").lower()
                    if href and (not link or rel == "alternate"):
                        link = href
                elif ct in ("published", "updated") and not pub:
                    pub = (child.text or "").strip()
                elif ct in ("summary", "content") and not desc:
                    desc = (child.text or "").strip()
            if title and link:
                items.append({
                    "title": title,
                    "url": link,
                    "feed_url": feed["url"],
                    "feed_title": feed["title"],
                    "pub_ts": parse_rss_ts(pub),
                    "snippet_raw": desc,
                })
    return items


def fetch_rss_fallback(feeds):
    collected = []
    if not feeds:
        return collected
    with ThreadPoolExecutor(max_workers=min(8, len(feeds))) as pool:
        futs = {pool.submit(fetch_single_rss, f): f for f in feeds}
        try:
            for fut in as_completed(futs, timeout=6):
                try:
                    collected.extend(fut.result())
                except Exception:
                    pass
        except Exception:
            pass
    return collected


def load_priority_patterns():
    """Load optional personal region/topic boost terms from env and memory files."""
    terms = []
    seen = set()

    def add_raw(raw):
        for part in re.split(r"[,;/|]+", raw or ""):
            cleaned = re.sub(r"[*_`\"']", "", part).strip()
            low = cleaned.lower()
            if len(low) >= 3 and low not in seen:
                seen.add(low)
                terms.append(cleaned)

    add_raw(os.environ.get("NEWS_PRIORITY_KEYWORDS", ""))

    mem_env = os.environ.get("NEWS_PRIORITY_MEMORY_FILES")
    if mem_env is None:
        state_root = os.environ.get("HEY_COMPUTER_STATE_DIR") or os.path.join(XDG_STATE_HOME, "hey-computer")
        mem_paths = [os.path.join(state_root, "memory.md")]
    else:
        mem_paths = [p.strip() for p in mem_env.split(":") if p.strip()]

    for path in mem_paths:
        if not os.path.isfile(path):
            continue
        try:
            with open(path, "r", encoding="utf-8", errors="ignore") as fh:
                for line in fh:
                    m = NEWS_INTERESTS_LINE_RE.match(line.strip())
                    if m:
                        add_raw(m.group(1))
        except OSError:
            continue

    patterns = []
    for term in terms:
        # Prefix-tolerant word start so e.g. "Finnisch" also matches "finnische"
        patterns.append(re.compile(r"(?<!\w)" + re.escape(term), re.IGNORECASE))
    return patterns


def matches_priority(entry, priority_patterns):
    if not priority_patterns:
        return False
    haystack = f"{entry.get('title') or ''} {entry.get('snippet') or ''}"
    return any(pat.search(haystack) for pat in priority_patterns)


def select_items(
    raw_items,
    feed_map,
    seen,
    target_date,
    window_hours,
    min_fallback_hours,
    max_items,
    snippet_len,
    round_robin=False,
    max_per_feed=99,
    ordered_feed_urls=None,
    prefer_nyt=False,
    balance_by_outlet=False,
    max_per_outlet=99,
    exclude_items=None,
    now_ts=None,
    priority_patterns=None,
    max_boosted=0,
):
    now_ts = int(dt.datetime.now(TZ).timestamp()) if now_ts is None else int(now_ts)
    seen_urls = set()
    seen_slugs = set()
    seen_toks = []
    for prev in exclude_items or []:
        prev_can = canonical_url(prev.get("url") or "")
        if prev_can:
            seen_urls.add(prev_can)
            seen_slugs.add(url_slug_key(prev_can))
        prev_toks = title_tokens(prev.get("title") or "")
        if prev_toks:
            seen_toks.append(prev_toks)
    candidates_primary = []
    candidates_fallback = []

    ordered = sorted(raw_items, key=lambda x: x.get("pub_ts", 0), reverse=True)
    for it in ordered:
        fmeta = feed_map.get(it["feed_url"]) or {"title": it.get("feed_title", ""), "tags": set()}
        tags = fmeta["tags"]
        url = (it.get("url") or "").strip()
        if not url or is_blocked_url(url, tags):
            continue
        can = canonical_url(url)
        if not can or can in seen_urls:
            continue
        prev_date = seen.get(can)
        if prev_date and prev_date < target_date:
            continue
        slug = url_slug_key(can)
        if slug in seen_slugs:
            continue
        title = strip_text(it.get("title") or "", max_len=140)
        if not title:
            continue
        toks = title_tokens(title)
        if toks and any(len(toks & prev) / max(len(toks | prev), 1) >= 0.65 for prev in seen_toks):
            continue

        pub_ts = it.get("pub_ts", 0)
        age_hours = (now_ts - pub_ts) / 3600.0 if pub_ts > 0 else 9999.0
        if age_hours > min_fallback_hours:
            continue

        seen_urls.add(can)
        seen_slugs.add(slug)
        if toks:
            seen_toks.append(toks)
        entry = {
            "feed_url": it["feed_url"],
            "feed_title": fmeta["title"] or it.get("feed_title") or "Feed",
            "published_local": dt.datetime.fromtimestamp(pub_ts, tz=TZ).strftime("%Y-%m-%d %H:%M") if pub_ts > 0 else "",
            "paywall": "paywall" if is_paywall(can, tags) else "free",
            "title": title,
            "url": can,
            "snippet": strip_text(it.get("snippet_raw") or "", max_len=snippet_len),
        }
        if age_hours <= window_hours:
            candidates_primary.append(entry)
        else:
            candidates_fallback.append(entry)

    pool = candidates_primary if len(candidates_primary) >= 3 or not candidates_fallback else (candidates_primary + candidates_fallback)

    boosted_picks = []
    boosted_urls = set()
    boosted_feed_counts = {}
    boosted_outlet_counts = {}
    if priority_patterns and max_boosted > 0:
        cap = min(max_boosted, max_items)
        for entry in pool:
            if len(boosted_picks) >= cap:
                break
            if not matches_priority(entry, priority_patterns):
                continue
            fu = entry["feed_url"]
            tags = feed_map.get(fu, {}).get("tags", set())
            okey = feed_outlet_key(fu, tags)
            # At most one boosted pick per outlet so one source never crowds the brief
            if boosted_outlet_counts.get(okey, 0) >= 1:
                continue
            boosted_picks.append(entry)
            boosted_urls.add(entry["url"])
            boosted_feed_counts[fu] = boosted_feed_counts.get(fu, 0) + 1
            boosted_outlet_counts[okey] = boosted_outlet_counts.get(okey, 0) + 1

    remaining_pool = [e for e in pool if e["url"] not in boosted_urls]
    remaining_limit = max(0, max_items - len(boosted_picks))
    if remaining_limit == 0:
        return boosted_picks[:max_items]
    if not round_robin:
        return boosted_picks + remaining_pool[:remaining_limit]

    by_feed = {}
    feed_order = []
    for entry in remaining_pool:
        fu = entry["feed_url"]
        if fu not in by_feed:
            by_feed[fu] = []
            feed_order.append(fu)
        feed_cap = max(0, max_per_feed - boosted_feed_counts.get(fu, 0))
        if len(by_feed[fu]) < feed_cap:
            by_feed[fu].append(entry)

    if ordered_feed_urls:
        preferred = [fu for fu in ordered_feed_urls if fu in by_feed]
        seen_pref = set(preferred)
        feed_order = preferred + [fu for fu in feed_order if fu not in seen_pref]

    def take_rr(feeds_subset, limit):
        out = []
        while len(out) < limit:
            progressed = False
            for fu in feeds_subset:
                if by_feed.get(fu):
                    out.append(by_feed[fu].pop(0))
                    progressed = True
                    if len(out) >= limit:
                        break
            if not progressed:
                break
        return out

    if balance_by_outlet:
        outlet_feeds = {}
        outlet_order = []
        for fu in feed_order:
            tags = feed_map.get(fu, {}).get("tags", set())
            okey = feed_outlet_key(fu, tags)
            if okey not in outlet_feeds:
                outlet_feeds[okey] = []
                outlet_order.append(okey)
            outlet_feeds[okey].append(fu)

        by_outlet = {
            okey: take_rr(
                outlet_feeds[okey],
                max(0, max_per_outlet - boosted_outlet_counts.get(okey, 0)),
            )
            for okey in outlet_order
        }
        out = []
        while len(out) < remaining_limit:
            progressed = False
            for okey in outlet_order:
                if by_outlet.get(okey):
                    out.append(by_outlet[okey].pop(0))
                    progressed = True
                    if len(out) >= remaining_limit:
                        break
            if not progressed:
                break
        return boosted_picks + out

    if prefer_nyt:
        nyt_feeds = [fu for fu in feed_order if "nyt" in feed_map.get(fu, {}).get("tags", set())]
        if nyt_feeds:
            music_feeds = [
                fu
                for fu in feed_order
                if fu not in nyt_feeds and "music-reads" in feed_map.get(fu, {}).get("tags", set())
            ]
            other_feeds = [
                fu
                for fu in feed_order
                if fu not in nyt_feeds and fu not in music_feeds
            ]
            selected = (
                take_rr(nyt_feeds, min(5, remaining_limit))
                + take_rr(other_feeds, min(1, max(0, remaining_limit - 5)))
                + take_rr(music_feeds, min(1, max(0, remaining_limit - 6)))
            )
            if len(selected) < remaining_limit:
                selected.extend(
                    take_rr(nyt_feeds + other_feeds + music_feeds, remaining_limit - len(selected))
                )
            return boosted_picks + selected
    return boosted_picks + take_rr(feed_order, remaining_limit)


def format_line(item, include_reading_hint=False):
    hint = f" | {item['reading_hint']}" if (include_reading_hint and item.get("reading_hint")) else ""
    return f"- [{item['feed_title']} | {item['published_local']} | {item['paywall']}{hint}] {item['title']} | {item['url']} | {item['snippet']}"


def build_unified_pool(
    local_raw,
    news_raw,
    longread_raw,
    feed_map,
    seen,
    target_date,
    mode,
    priority_patterns=None,
    now_ts=None,
):
    """Build one score-ranked, outlet-balanced news pool without regional or longread buckets."""
    now_ts = int(dt.datetime.now(TZ).timestamp()) if now_ts is None else int(now_ts)
    daily_window = 36 if mode == "workday" else 48
    longread_window = 240
    max_total = 14 if mode == "day_off" else 12
    max_per_outlet = 3
    snippet_len = 240

    # Combine all raw items with their role metadata so dedupe happens across one pool
    seen_urls = set()
    seen_slugs = set()
    seen_toks = []
    scored = []

    tagged_raw = []
    for it in local_raw:
        tagged_raw.append(("local", it))
    for it in news_raw:
        tagged_raw.append(("news", it))
    for it in longread_raw:
        tagged_raw.append(("long", it))

    # Process newest first so canonical dedupe keeps freshest copy
    tagged_raw.sort(key=lambda pair: pair[1].get("pub_ts", 0), reverse=True)

    for bucket, it in tagged_raw:
        fu = it["feed_url"]
        fmeta = feed_map.get(fu) or {"title": it.get("feed_title", ""), "tags": set()}
        tags = fmeta["tags"]
        url = (it.get("url") or "").strip()
        if not url or is_blocked_url(url, tags):
            continue
        can = canonical_url(url)
        if not can or can in seen_urls:
            continue
        prev_date = seen.get(can)
        if prev_date and prev_date < target_date:
            continue
        slug = url_slug_key(can)
        if slug in seen_slugs:
            continue
        title = strip_text(it.get("title") or "", max_len=140)
        if not title:
            continue
        toks = title_tokens(title)
        if toks and any(len(toks & prev) / max(len(toks | prev), 1) >= 0.65 for prev in seen_toks):
            continue

        pub_ts = it.get("pub_ts", 0)
        age_hours = (now_ts - pub_ts) / 3600.0 if pub_ts > 0 else 9999.0
        max_age = longread_window if bucket == "long" else 72
        if age_hours > max_age:
            continue
        in_primary = age_hours <= (longread_window if bucket == "long" else daily_window)

        seen_urls.add(can)
        seen_slugs.add(slug)
        if toks:
            seen_toks.append(toks)

        is_feature = bool(tags & WEEKEND_TAGS) or bucket == "long"
        snippet = strip_text(it.get("snippet_raw") or "", max_len=snippet_len)
        entry = {
            "feed_url": fu,
            "feed_title": fmeta["title"] or it.get("feed_title") or "Feed",
            "published_local": dt.datetime.fromtimestamp(pub_ts, tz=TZ).strftime("%Y-%m-%d %H:%M") if pub_ts > 0 else "",
            "paywall": "paywall" if is_paywall(can, tags) else "free",
            "title": title,
            "url": can,
            "snippet": snippet,
            "reading_hint": "deep piece" if (is_feature and "hamburg" not in tags and "news" not in tags) else "",
            "_outlet": feed_outlet_key(fu, tags),
            "_bucket": bucket,
            "_pub_ts": pub_ts,
        }

        # Score by relevance + freshness rather than geographic grouping
        if bucket == "long":
            freshness = max(0.0, 10.0 - (age_hours / 24.0))
        else:
            freshness = max(0.0, 12.0 - (age_hours / 4.0))
        score = freshness + (2.0 if in_primary else -3.0)
        if matches_priority(entry, priority_patterns):
            score += 24.0
        if bucket == "local":
            score += 2.5
        elif is_feature and mode == "day_off":
            score += 1.5
        if len(snippet) >= 120:
            score += 1.0
        entry["_score"] = score
        scored.append((score, pub_ts, entry))

    scored.sort(key=lambda row: (-row[0], -row[1]))

    selected = []
    selected_urls = set()
    outlet_counts = {}
    feed_counts = {}
    bucket_counts = {"local": 0, "news": 0, "long": 0}
    local_cap = 2 if news_raw else 6
    long_cap = 5 if mode == "day_off" else 3
    long_reserve = 4 if mode == "day_off" else 2

    def try_take(entry):
        okey = entry["_outlet"]
        fu = entry["feed_url"]
        bkt = entry["_bucket"]
        if entry["url"] in selected_urls:
            return False
        if outlet_counts.get(okey, 0) >= max_per_outlet:
            return False
        if feed_counts.get(fu, 0) >= 2 and not (bkt == "local" and not news_raw):
            return False
        if bkt == "local" and bucket_counts["local"] >= local_cap:
            return False
        if bkt == "long" and bucket_counts["long"] >= long_cap:
            return False
        selected_urls.add(entry["url"])
        outlet_counts[okey] = outlet_counts.get(okey, 0) + 1
        feed_counts[fu] = feed_counts.get(fu, 0) + 1
        bucket_counts[bkt] = bucket_counts.get(bkt, 0) + 1
        selected.append(entry)
        return True

    # 1. Guarantee up to 2 personal-interest boosted items (1 per outlet)
    prio_outlets = set()
    for _score, _ts, entry in scored:
        if len(prio_outlets) >= 2:
            break
        if matches_priority(entry, priority_patterns) and entry["_outlet"] not in prio_outlets:
            if try_take(entry):
                prio_outlets.add(entry["_outlet"])

    # 2. Reserve deep-feature slots so wire bulletins don't starve essays/magazine pieces
    for _score, _ts, entry in scored:
        if bucket_counts["long"] >= long_reserve or len(selected) >= max_total:
            break
        if entry["_bucket"] == "long":
            try_take(entry)

    # 3. Fill remaining slots by overall score
    for _score, _ts, entry in scored:
        if len(selected) >= max_total:
            break
        try_take(entry)

    # Interleave final list by score + recency so regions and deep pieces are never grouped in buckets
    selected.sort(key=lambda e: (-e["_score"], -e["_pub_ts"]))
    return [{k: v for k, v in e.items() if not k.startswith("_")} for e in selected]


def bound_lines(items, max_chars, include_reading_hint=False):
    lines = []
    total = 0
    for item in items:
        line = format_line(item, include_reading_hint=include_reading_hint)
        if total + len(line) + 1 > max_chars and lines:
            break
        lines.append(line)
        total += len(line) + 1
    return lines


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--mode", choices=["workday", "day_off"], default="workday")
    ap.add_argument("--date", help="Target YYYY-MM-DD")
    ap.add_argument("--refresh", action="store_true")
    ap.add_argument("--cached-only", action="store_true")
    ap.add_argument("--unified", action="store_true", help="Emit one score-ranked news_items pool (no regional/longread buckets)")
    ap.add_argument("--json", action="store_true")
    args = ap.parse_args()

    target_date = args.date or dt.datetime.now(TZ).date().isoformat()
    feeds = parse_feeds()
    local_feeds = [f for f in feeds if "hamburg" in f["tags"]]
    news_feeds = [f for f in feeds if "news" in f["tags"] and "hamburg" not in f["tags"]]
    longread_feeds = [f for f in feeds if (f["tags"] & WEEKEND_TAGS)]

    target_feeds = []
    seen_target_urls = set()
    for group in (local_feeds, news_feeds, longread_feeds):
        for f in group:
            if f["url"] not in seen_target_urls:
                seen_target_urls.add(f["url"])
                target_feeds.append(f)
    feed_map = {f["url"]: f for f in target_feeds}

    maybe_refresh_cache(force_refresh=args.refresh, cached_only=args.cached_only)
    source = "newsboat_cache"
    raw_items = query_cache_items(list(feed_map.keys()))
    if raw_items is None or (len(raw_items) == 0 and not args.cached_only):
        source = "rss_fallback"
        raw_items = fetch_rss_fallback(target_feeds)

    seen = load_seen(target_date)
    priority_patterns = load_priority_patterns()
    local_urls = {f["url"] for f in local_feeds}
    news_urls = {f["url"] for f in news_feeds}
    longread_urls = {f["url"] for f in longread_feeds}

    daily_window = 36 if args.mode == "workday" else 48
    local_raw = [x for x in raw_items if x["feed_url"] in local_urls]
    news_raw = [x for x in raw_items if x["feed_url"] in news_urls]
    longread_raw = [x for x in raw_items if x["feed_url"] in longread_urls]

    if args.unified:
        unified_selected = build_unified_pool(
            local_raw,
            news_raw,
            longread_raw,
            feed_map,
            seen,
            target_date,
            args.mode,
            priority_patterns=priority_patterns,
        )
        unified_budget = 4600 if args.mode == "day_off" else 3800
        unified_lines = bound_lines(unified_selected, unified_budget, include_reading_hint=True)
        unified_emitted = unified_selected[: len(unified_lines)]
        status = "ok" if unified_emitted else "empty"

        for item in unified_emitted:
            seen[item["url"]] = target_date
        try:
            save_seen(seen)
        except Exception:
            pass

        if args.json:
            print(json.dumps({
                "news_mode": args.mode,
                "news_status": status,
                "news_source": source,
                "news_items": unified_emitted,
            }, ensure_ascii=False, indent=2))
            return

        print(f"news_mode: {args.mode}")
        print(f"news_status: {status}")
        print(f"news_source: {source}")
        print("news_items:" if unified_lines else "news_items: none")
        for line in unified_lines:
            print(line)
        return

    multi_local = len(local_feeds) > 1

    local_selected = select_items(
        local_raw,
        feed_map,
        seen,
        target_date,
        window_hours=daily_window,
        min_fallback_hours=72,
        max_items=3 if news_urls else 6,
        snippet_len=140,
        round_robin=multi_local,
        max_per_feed=2 if multi_local else 6,
        balance_by_outlet=multi_local,
        max_per_outlet=2 if multi_local else 6,
    )

    news_selected = []
    if news_urls:
        news_selected = select_items(
            news_raw,
            feed_map,
            seen,
            target_date,
            window_hours=daily_window,
            min_fallback_hours=72,
            max_items=12 if args.mode == "day_off" else 10,
            snippet_len=140,
            round_robin=True,
            max_per_feed=2,
            balance_by_outlet=True,
            max_per_outlet=2,
            exclude_items=local_selected,
            priority_patterns=priority_patterns,
            max_boosted=2,
        )

    if news_urls and not news_selected and local_raw:
        local_selected = select_items(
            local_raw,
            feed_map,
            seen,
            target_date,
            window_hours=daily_window,
            min_fallback_hours=72,
            max_items=6,
            snippet_len=140,
            round_robin=multi_local,
            max_per_feed=3 if multi_local else 6,
            balance_by_outlet=multi_local,
            max_per_outlet=3 if multi_local else 6,
        )

    local_lines = bound_lines(local_selected, 1500)
    news_lines = bound_lines(news_selected, 3400 if args.mode == "day_off" else 2800)
    local_emitted = local_selected[: len(local_lines)]
    news_emitted = news_selected[: len(news_lines)]

    longread_selected = []
    if longread_urls:
        longread_selected = select_items(
            [x for x in raw_items if x["feed_url"] in longread_urls],
            feed_map,
            seen,
            target_date,
            window_hours=240,
            min_fallback_hours=336,
            max_items=8 if args.mode == "day_off" else 4,
            snippet_len=160,
            round_robin=True,
            max_per_feed=3 if args.mode == "day_off" else 2,
            ordered_feed_urls=[f["url"] for f in longread_feeds],
            prefer_nyt=True,
            exclude_items=local_emitted + news_emitted,
            priority_patterns=priority_patterns,
            max_boosted=1,
        )

    longread_lines = bound_lines(longread_selected, 2800 if args.mode == "day_off" else 1600)
    longread_emitted = longread_selected[: len(longread_lines)]
    status = "ok" if (local_emitted or news_emitted or longread_emitted) else "empty"

    for item in local_emitted + news_emitted + longread_emitted:
        seen[item["url"]] = target_date
    try:
        save_seen(seen)
    except Exception:
        pass

    if args.json:
        print(json.dumps({
            "news_mode": args.mode,
            "news_status": status,
            "news_source": source,
            "local_news_items": local_emitted,
            "news_items": news_emitted,
            "longread_items": longread_emitted,
            "weekend_reading_items": longread_emitted,
        }, ensure_ascii=False, indent=2))
        return

    print(f"news_mode: {args.mode}")
    print(f"news_status: {status}")
    print(f"news_source: {source}")
    print("local_news_items:" if local_lines else "local_news_items: none")
    for line in local_lines:
        print(line)
    print("news_items:" if news_lines else "news_items: none")
    for line in news_lines:
        print(line)
    print("longread_items:" if longread_lines else "longread_items: none")
    for line in longread_lines:
        print(line)


if __name__ == "__main__":
    main()
