# Shell-gated proactive automation for hey-computer (#26, #33, #34, plan-my-day):
# - `location`: classifies current environment as `work`, `home`, or `other`
#   using connected monitor descriptions/models (`hyprctl monitors -j`) and
#   optional user-local `~/.config/hey-computer/locations.json` rules (IP prefix,
#   default gateway, monitor substrings, or per-location `{city,latitude,longitude}`
#   overrides — keeping private IPs and network names out of git).
# - `weather [location]`: fetches today's Open-Meteo daily forecast using VPN-safe
#   coordinates, persists 14 days atomically in `weather-history.json`, and emits
#   a deterministic day-over-day delta (`changed`, `unchanged`, or `unavailable`).
# - `workday [--refresh] [--cached-only] [--json|--quiet]`: deterministic 0-token
#   multi-signal 3-calendar workday & StandUp detector backed by a 30-minute TTL
#   cache in `$STATE_DIR/workday.json` (mode `0600`). Queries personal primary,
#   work primary, and `de.german#holiday@group.v.calendar.google.com` via
#   `LocalDirectoryCredentialStore`, emitting `work_windows`, `work_minutes`,
#   `work_mode`, `standup_status`, and `standup_window`.
# - `collect-morning-digest`: fast 0-token pre-collector for hey-computer's native
#   `[scheduler.jobs.morning-digest]` cron (`*/5 5-14 * * *`). Queries
#   `hey-computer schedule show morning-digest --json` (`last_run_at`,
#   `last_status`, and `recent_turns[]`) with fail-closed fallback to
#   scheduler-injected `HEY_COMPUTER_SCHEDULE_*` env vars: exits 0 with empty
#   stdout when state cannot be verified, when today already
#   succeeded/suppressed/is active, when within a 15-minute failure retry
#   cooldown, or while locked/offline (bypassed when
#   `HEY_COMPUTER_SCHEDULE_MANUAL=1`); otherwise prints `date`, `location`,
#   `workday_*` / `work_*` / `standup_*`, and the deterministic `weather_*` block
#   so the scheduler wakes the agent.
# - `collect-pre-daily`: fast 0-token pre-collector for `[scheduler.jobs.pre-daily]`
#   (`weekdays 09:56`). Exits 0 with empty stdout while locked/offline, away from
#   work/home, on a `day_off`, or when `standup_status` is `declined`/`none`
#   (bypassed when `HEY_COMPUTER_SCHEDULE_MANUAL=1`); appends `active_roter_faden`
#   and `active_plan_tasks` when `$STATE_DIR/day-plan-$today.json` has
#   `pre_daily_sync == true`.
# - `collect-day-plan-checkin [slot_id]`: 0-token pre-collector gate for dynamic
#   day-plan reassessment check-ins. Requires `$STATE_DIR/day-plan-$today.json`,
#   defers `in 20m` (<= 2 times, before 18:00 local) if locked/offline or in a
#   live dual-calendar meeting (excluding `Arbeit`, `Focus:`, and day-plan blocks),
#   skips at 0 tokens if all `planned_items` are already ticked off in
#   `Journal/$today.md`, and otherwise prints structured key-values to wake the
#   reassessment turn.
# - `morning-digest` / `pre-daily`: manual CLI runners retained for ad-hoc testing.
# - `matchday [--refresh] [--cached-only] [--json] [--date YYYY-MM-DD] [--days N]`:
#   zero-LLM soccer fixture cache & formatter backed by `golazo matchday --json`
#   in `$STATE_DIR/matchday.json` (0600).
# - `collect-tornqvist-monthly` / `mark-tornqvist-imported`: beginning-of-month
#   window (starting on the 25th of the prior month through the 10th) gated by
#   `$STATE_DIR/tornqvist-seasonal.json`; automatically stops once imported.
# - `collect-pre-meeting` / `pre-meeting`: zero-token pre-meeting dossier gate
#   reading `$XDG_RUNTIME_DIR/waybar-gcal/events.tsv` locally (0 API calls) in
#   the 5-11m lookahead window, deduped in `$STATE_DIR/pre-meeting-seen.json`.
# - `collect-evening-wrapup` / `gather-evening-wrapup` / `write-evening-wrapup`
#   / `cancel-day-plan-checkins` / `evening-wrapup`: workday `work_windows`-aware
#   end-of-day wrap-up sharing `$STATE_DIR/evening-wrapup.json` with on-demand
#   runs, compacting today's git commits & `recall`, and atomically rewriting
#   `## Evening Wrap-Up` in `Journal/YYYY-MM-DD.md` without rollover checkboxes.
{
  pkgs,
  lib,
  config,
  systemArgs,
  host,
  scripts,
  helpers,
  ...
}: let
  hmCfg = config.home-manager.users.${systemArgs.username};
  hcCfg = hmCfg.programs.configured.hey-computer;
  heyComputer = lib.getExe hmCfg.programs.hey-computer.package;
  defaultCity = hmCfg.programs.configured.waybar.weatherLocation or "Hamburg";
  defaultLat = toString (hmCfg.services.configured.darkman.latitude or 53.54);
  defaultLon = toString (hmCfg.services.configured.darkman.longitude or 9.98);
  workEnabled = hcCfg.work.enable or (systemArgs.useWorkProfileByDefault or false);
  personalGoogleEmail =
    hcCfg.personalEmail
    or (
      if (systemArgs.useWorkProfileByDefault or false)
      then "marius.niveri@gmail.com"
      else systemArgs.git.email
    );
  workGoogleEmail =
    hcCfg.work.email
    or (
      if (systemArgs.useWorkProfileByDefault or false)
      then systemArgs.git.email
      else "marius@meetovo.de"
    );
  vaultDir =
    if (systemArgs.obsidianVault or null) != null
    then "${hmCfg.home.homeDirectory}/Documents/${systemArgs.obsidianVault}"
    else "";
  googleCredsDir =
    hcCfg.googleWorkspace.credentialsDir
    or "${hmCfg.xdg.stateHome}/google-workspace-mcp/credentials";
  googleWorkspacePython = pkgs.python3.withPackages (_: pkgs.google-workspace-mcp.dependencies);
  googleWorkspaceSitePackages = "${pkgs.google-workspace-mcp}/${pkgs.python3.sitePackages}";
  authorGitNames = lib.unique (
    lib.filter (s: s != "") [
      (systemArgs.git.name or "")
      (systemArgs.git.email or "")
      personalGoogleEmail
      (
        if workEnabled
        then workGoogleEmail
        else ""
      )
    ]
  );
  authorGitNamesFile = pkgs.writeText "hey-computer-git-authors.json" (builtins.toJSON authorGitNames);
  preDailyEnabled = hcCfg.proactive.preDaily.enable or workEnabled;
  preMeetingLookaheadMin = toString (hcCfg.proactive.preMeeting.lookaheadMinSecs or 300);
  preMeetingLookaheadMax = toString (hcCfg.proactive.preMeeting.lookaheadMaxSecs or 660);
  preMeetingSkipPatternsFile = pkgs.writeText "pre-meeting-skip-patterns.json" (
    builtins.toJSON (hcCfg.proactive.preMeeting.skipPatterns or [
      "^arbeit(?:\\b|[\\s:–—-]|$)"
      "^focus:"
      "\\[hey-computer:day-plan:"
      "\\b(?:lunch|mittagessen|pause|break|commute|pendeln|fahrt|gym|workout|sport|training|laufen|yoga|bouldern|einkaufen|groceries|haushalt|kochen|sleep|blocker?|hold|busy|tentative|buffer|no\\s+meetings|urlaub|frei|vacation|pto|krank|feiertag|ooo|out\\s+of\\s+office)\\b"
    ])
  );
  eveningDefaultTime = hcCfg.proactive.eveningWrapup.defaultTime or "17:45";
  eveningLeadMinutes = toString (hcCfg.proactive.eveningWrapup.leadMinutes or 15);
  eveningEarliestTime = hcCfg.proactive.eveningWrapup.earliestTime or "14:00";
  eveningLatestTime = hcCfg.proactive.eveningWrapup.latestTime or "20:30";
  hasGolazo = host.isDev or false;

  localNewsScript = pkgs.writeText "hey-computer-local-news.py" ''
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
    import sys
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
        with ThreadPoolExecutor(max_workers=4) as pool:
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


    def select_items(raw_items, feed_map, seen, target_date, window_hours, min_fallback_hours, max_items, snippet_len, round_robin=False, max_per_feed=99, ordered_feed_urls=None):
        now_ts = int(dt.datetime.now(TZ).timestamp())
        seen_urls = set()
        seen_slugs = set()
        seen_toks = []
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
        if not round_robin:
            return pool[:max_items]

        by_feed = {}
        feed_order = []
        for entry in pool:
            fu = entry["feed_url"]
            if fu not in by_feed:
                by_feed[fu] = []
                feed_order.append(fu)
            if len(by_feed[fu]) < max_per_feed:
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
                take_rr(nyt_feeds, min(5, max_items))
                + take_rr(other_feeds, min(1, max(0, max_items - 5)))
                + take_rr(music_feeds, min(1, max(0, max_items - 6)))
            )
            if len(selected) < max_items:
                selected.extend(
                    take_rr(nyt_feeds + other_feeds + music_feeds, max_items - len(selected))
                )
            return selected
        return take_rr(feed_order, max_items)


    def format_line(item):
        return f"- [{item['feed_title']} | {item['published_local']} | {item['paywall']}] {item['title']} | {item['url']} | {item['snippet']}"


    def bound_lines(items, max_chars):
        lines = []
        total = 0
        for item in items:
            line = format_line(item)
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
        ap.add_argument("--json", action="store_true")
        args = ap.parse_args()

        target_date = args.date or dt.datetime.now(TZ).date().isoformat()
        feeds = parse_feeds()
        local_feeds = [f for f in feeds if "hamburg" in f["tags"]]
        weekend_feeds = [f for f in feeds if (f["tags"] & WEEKEND_TAGS)] if args.mode == "day_off" else []
        target_feeds = local_feeds + [f for f in weekend_feeds if f["url"] not in {x["url"] for x in local_feeds}]
        feed_map = {f["url"]: f for f in target_feeds}

        maybe_refresh_cache(force_refresh=args.refresh, cached_only=args.cached_only)
        source = "newsboat_cache"
        raw_items = query_cache_items(list(feed_map.keys()))
        if raw_items is None or (len(raw_items) == 0 and not args.cached_only):
            source = "rss_fallback"
            raw_items = fetch_rss_fallback(target_feeds)

        seen = load_seen(target_date)
        local_urls = {f["url"] for f in local_feeds}
        weekend_urls = {f["url"] for f in weekend_feeds}

        local_selected = select_items(
            [x for x in raw_items if x["feed_url"] in local_urls],
            feed_map,
            seen,
            target_date,
            window_hours=36 if args.mode == "workday" else 48,
            min_fallback_hours=72,
            max_items=6,
            snippet_len=140,
        )
        weekend_selected = []
        if args.mode == "day_off" and weekend_urls:
            already_urls = {x["url"] for x in local_selected}
            weekend_selected = select_items(
                [x for x in raw_items if x["feed_url"] in weekend_urls and canonical_url(x["url"]) not in already_urls],
                feed_map,
                seen,
                target_date,
                window_hours=240,
                min_fallback_hours=336,
                max_items=8,
                snippet_len=160,
                round_robin=True,
                max_per_feed=3,
                ordered_feed_urls=[f["url"] for f in weekend_feeds],
            )

        local_lines = bound_lines(local_selected, 1500)
        weekend_lines = bound_lines(weekend_selected, 2800) if args.mode == "day_off" else []
        status = "ok" if (local_lines or weekend_lines) else "empty"

        for item in local_selected[: len(local_lines)] + weekend_selected[: len(weekend_lines)]:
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
                "local_news_items": local_selected[: len(local_lines)],
                "weekend_reading_items": weekend_selected[: len(weekend_lines)],
            }, ensure_ascii=False, indent=2))
            return

        print(f"news_mode: {args.mode}")
        print(f"news_status: {status}")
        print(f"news_source: {source}")
        print("local_news_items:" if local_lines else "local_news_items: none")
        for line in local_lines:
            print(line)
        if args.mode == "day_off":
            print("weekend_reading_items:" if weekend_lines else "weekend_reading_items: none")
            for line in weekend_lines:
                print(line)


    if __name__ == "__main__":
        main()
  '';

  workdayCheckScript = pkgs.writeText "hey-computer-workday.py" ''
    import json
    import logging
    import os
    import re
    import sys
    import tempfile
    import time
    from datetime import date, datetime, timedelta
    from urllib.parse import quote
    from zoneinfo import ZoneInfo

    import requests
    from google.auth.transport.requests import Request as GoogleAuthRequest

    logging.getLogger("auth").setLevel(logging.CRITICAL)

    HOLIDAY_CALENDAR_ID = "de.german#holiday@group.v.calendar.google.com"
    DAY_PLAN_TAG = "[hey-computer:day-plan:"

    ARBEIT_RE = re.compile(r"^arbeit(?:\b|[\s:–—-]|$)", re.IGNORECASE)
    HEIMATBUERO_RE = re.compile(
        r"(?:heimatb[uü]ro|home\s*-?\s*office|remote|\bwfh\b)",
        re.IGNORECASE,
    )
    STANDUP_RE = re.compile(r"\b(?:stand[\s-]?up|daily)\b", re.IGNORECASE)
    FOCUS_RE = re.compile(r"^focus:", re.IGNORECASE)
    ABSENCE_RE = re.compile(
        r"(?i)(?:^frei$|\b(?:"
        r"urlaub|vacation|pto|time\s+off|day\s+off|freier?\s+tag|"
        r"gleittag|flex\s+day|sonderurlaub|überstundenabbau|elternzeit|"
        r"out\s+of\s+office|ooo|abwesend|krank|krankmeldung|"
        r"sick(?:\s+day|\s+leave)?|feiertag|public\s+holiday|bank\s+holiday"
        r")\b)"
    )


    class _TimeoutSession(requests.Session):
        def __init__(self, timeout: float = 5.0) -> None:
            super().__init__()
            self._timeout = timeout

        def request(self, *args, **kwargs):
            kwargs.setdefault("timeout", self._timeout)
            return super().request(*args, **kwargs)


    def get_local_tz():
        tz_name = os.environ.get("WORKDAY_TZ") or os.environ.get("TZ") or "Europe/Berlin"
        try:
            return ZoneInfo(tz_name)
        except Exception:
            return datetime.now().astimezone().tzinfo


    def write_json_atomic(path: str, payload: dict) -> None:
        parent = os.path.dirname(path) or "."
        os.makedirs(parent, mode=0o700, exist_ok=True)
        fd, tmp_path = tempfile.mkstemp(dir=parent, prefix=".tmp-workday-")
        try:
            os.chmod(tmp_path, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                json.dump(payload, fh, ensure_ascii=False)
                fh.write("\n")
            os.replace(tmp_path, path)
        except Exception:
            try:
                os.unlink(tmp_path)
            except OSError:
                pass
            raise


    def _parse_iso_dt(raw: str, tz) -> datetime:
        dt = datetime.fromisoformat(raw.replace("Z", "+00:00"))
        if dt.tzinfo is None:
            return dt.replace(tzinfo=tz)
        return dt.astimezone(tz)


    def _self_response_status(event: dict) -> str | None:
        for att in event.get("attendees") or []:
            if isinstance(att, dict) and att.get("self") is True:
                status = att.get("responseStatus")
                if isinstance(status, str) and status:
                    return status
        return None


    def _is_declined_by_self(event: dict) -> bool:
        return _self_response_status(event) == "declined"


    def _is_transparent(event: dict) -> bool:
        return (event.get("transparency") or "opaque").strip().lower() == "transparent"


    def _event_span_for_day(
        event: dict,
        today: date,
        day_start: datetime,
        day_end: datetime,
        tz,
    ) -> tuple[bool, datetime, datetime] | None:
        start = event.get("start") or {}
        end = event.get("end") or {}
        is_all_day = "date" in start and "dateTime" not in start
        if is_all_day:
            try:
                start_date = date.fromisoformat(start["date"])
                end_date = (
                    date.fromisoformat(end["date"])
                    if "date" in end
                    else start_date + timedelta(days=1)
                )
            except (TypeError, ValueError):
                return None
            if not (start_date <= today < end_date):
                return None
            return True, day_start, day_end

        if "dateTime" in start:
            try:
                ev_start = _parse_iso_dt(start["dateTime"], tz)
                ev_end = (
                    _parse_iso_dt(end["dateTime"], tz)
                    if "dateTime" in end
                    else ev_start
                )
            except (TypeError, ValueError):
                return None
            if ev_end == ev_start:
                if not (day_start <= ev_start < day_end):
                    return None
            elif not (ev_end > day_start and ev_start < day_end):
                return None
            return False, ev_start, ev_end

        return None


    def _merge_windows(
        windows: list[tuple[datetime, datetime]],
        day_start: datetime,
        day_end: datetime,
    ) -> list[tuple[datetime, datetime]]:
        clamped: list[tuple[datetime, datetime]] = []
        for s, e in windows:
            cs = max(s, day_start)
            ce = min(e, day_end)
            if ce > cs:
                clamped.append((cs, ce))
        if not clamped:
            return []
        clamped.sort(key=lambda w: (w[0], w[1]))
        merged = [clamped[0]]
        for s, e in clamped[1:]:
            prev_s, prev_e = merged[-1]
            if s <= prev_e:
                merged[-1] = (prev_s, max(prev_e, e))
            else:
                merged.append((s, e))
        return merged


    def _fmt_window(start: datetime, end: datetime) -> str:
        return f"{start.strftime('%H:%M')}–{end.strftime('%H:%M')}"


    def is_hamburg_legal_holiday(
        event: dict,
        today: date,
        tz=None,
    ) -> bool:
        if not isinstance(event, dict) or event.get("status") == "cancelled":
            return False
        if tz is None:
            tz = get_local_tz()
        day_start = datetime(today.year, today.month, today.day, 0, 0, 0, tzinfo=tz)
        next_day = today + timedelta(days=1)
        day_end = datetime(next_day.year, next_day.month, next_day.day, 0, 0, 0, tzinfo=tz)
        if _event_span_for_day(event, today, day_start, day_end, tz) is None:
            return False

        desc = (event.get("description") or "").strip().lower()
        if not desc:
            return False
        if "halbtägiger feiertag" in desc or "halbtaegiger feiertag" in desc:
            return False
        if "gesetzlicher feiertag" in desc:
            return True
        if "feiertag in" in desc and "hamburg" in desc:
            return True
        return False


    def _build_result(
        *,
        today_str: str,
        checked_at: int,
        status: str,
        is_workday: bool,
        reason: str,
        arbeit_event: str | None = None,
        override_event: str | None = None,
        work_windows: str | None = None,
        work_minutes: int = 0,
        work_mode: str | None = None,
        standup_status: str = "none",
        standup_window: str | None = None,
    ) -> dict:
        return {
            "date": today_str,
            "checked_at": checked_at,
            "status": status,
            "is_workday": is_workday,
            "workday": is_workday,
            "reason": reason,
            "arbeit_event": arbeit_event,
            "override_event": override_event,
            "work_windows": work_windows,
            "work_minutes": work_minutes,
            "work_mode": work_mode,
            "standup_status": standup_status,
            "standup_window": standup_window,
        }


    def evaluate_calendars(
        personal_events: list[dict],
        work_events: list[dict],
        holiday_events: list[dict],
        today: date,
        tz=None,
        checked_at: int | None = None,
        work_enabled: bool = True,
        work_calendar_ok: bool = True,
    ) -> dict:
        if tz is None:
            tz = get_local_tz()
        if checked_at is None:
            checked_at = int(time.time())

        today_str = today.isoformat()
        if not work_enabled:
            return _build_result(
                today_str=today_str,
                checked_at=checked_at,
                status="day_off",
                is_workday=False,
                reason="work_disabled",
                standup_status="none",
            )

        if today.isoweekday() in (6, 7):
            return _build_result(
                today_str=today_str,
                checked_at=checked_at,
                status="day_off",
                is_workday=False,
                reason="weekend",
                standup_status="none",
            )

        day_start = datetime(today.year, today.month, today.day, 0, 0, 0, tzinfo=tz)
        next_day = today + timedelta(days=1)
        day_end = datetime(next_day.year, next_day.month, next_day.day, 0, 0, 0, tzinfo=tz)

        arbeit_summary: str | None = None
        arbeit_raw_windows: list[tuple[datetime, datetime]] = []
        is_heimatbuero = False
        ooo_candidates: list[tuple[str, datetime, datetime]] = []
        all_day_override: str | None = None
        personal_timed_other: list[tuple[datetime, datetime]] = []

        for ev in personal_events or []:
            if not isinstance(ev, dict) or ev.get("status") == "cancelled":
                continue
            if _is_declined_by_self(ev):
                continue

            span = _event_span_for_day(ev, today, day_start, day_end, tz)
            if span is None:
                continue
            is_all_day, ev_start, ev_end = span
            summary = (ev.get("summary") or "").strip()
            location = (ev.get("location") or "").strip()
            desc = ev.get("description") or ""
            event_type = ev.get("eventType") or "default"

            if is_all_day:
                label = summary or "Out of office"
            else:
                time_span = _fmt_window(ev_start, ev_end)
                label = f"{summary} ({time_span})" if summary else f"Out of office ({time_span})"

            if event_type == "outOfOffice":
                ooo_candidates.append((label, ev_start, ev_end))

            if is_all_day and not _is_transparent(ev) and summary and ABSENCE_RE.search(summary):
                if all_day_override is None:
                    all_day_override = summary

            if not is_all_day and summary and ARBEIT_RE.match(summary):
                if arbeit_summary is None:
                    arbeit_summary = summary
                arbeit_raw_windows.append((ev_start, ev_end))
                if HEIMATBUERO_RE.search(summary) or HEIMATBUERO_RE.search(location):
                    is_heimatbuero = True
            elif (
                not is_all_day
                and event_type not in ("outOfOffice", "workingLocation", "focusTime", "birthday")
                and not FOCUS_RE.match(summary)
                and DAY_PLAN_TAG not in desc
            ):
                personal_timed_other.append((ev_start, ev_end))

        merged_arbeit = _merge_windows(arbeit_raw_windows, day_start, day_end)
        work_windows = (
            ", ".join(_fmt_window(s, e) for s, e in merged_arbeit)
            if merged_arbeit
            else None
        )
        work_minutes = int(
            round(sum((e - s).total_seconds() for s, e in merged_arbeit) / 60.0)
        )
        work_mode = (
            ("heimatbuero" if is_heimatbuero else "office")
            if merged_arbeit
            else None
        )
        arbeit_event = (
            f"{arbeit_summary or 'Arbeit'} ({work_windows})"
            if merged_arbeit and work_windows
            else None
        )

        # Inspect work primary calendar for StandUp, OOO/absence, and other meetings.
        standup_candidates: list[tuple[str, datetime, datetime, str]] = []
        other_work_meetings: list[str] = []

        for ev in work_events or []:
            if not isinstance(ev, dict) or ev.get("status") == "cancelled":
                continue

            span = _event_span_for_day(ev, today, day_start, day_end, tz)
            if span is None:
                continue
            is_all_day, ev_start, ev_end = span
            summary = (ev.get("summary") or "").strip()
            desc = ev.get("description") or ""
            event_type = ev.get("eventType") or "default"
            self_status = _self_response_status(ev)

            if not is_all_day and summary and STANDUP_RE.search(summary):
                st = self_status or "accepted"
                label = f"{summary} ({_fmt_window(ev_start, ev_end)})"
                standup_candidates.append((st, ev_start, ev_end, label))
                continue

            if self_status == "declined":
                continue

            if is_all_day:
                label = summary or "Out of office"
            else:
                time_span = _fmt_window(ev_start, ev_end)
                label = f"{summary} ({time_span})" if summary else f"Out of office ({time_span})"

            if event_type == "outOfOffice":
                ooo_candidates.append((label, ev_start, ev_end))
                continue

            if is_all_day and not _is_transparent(ev) and summary and ABSENCE_RE.search(summary):
                if all_day_override is None:
                    all_day_override = summary
                continue

            if (
                not is_all_day
                and event_type not in ("workingLocation", "focusTime", "birthday")
                and not FOCUS_RE.match(summary)
                and DAY_PLAN_TAG not in desc
            ):
                attendees = [a for a in (ev.get("attendees") or []) if isinstance(a, dict)]
                if len(attendees) > 1 or self_status == "accepted":
                    other_work_meetings.append(label)

        standup_status = "none" if work_calendar_ok else "unknown"
        standup_window: str | None = None
        standup_span: tuple[datetime, datetime] | None = None
        standup_label: str | None = None
        if standup_candidates:
            chosen = next(
                (c for c in standup_candidates if c[0] != "declined"),
                standup_candidates[0],
            )
            standup_status, s_start, s_end, standup_label = chosen
            standup_span = (s_start, s_end)
            standup_window = _fmt_window(s_start, s_end)

        common = dict(
            today_str=today_str,
            checked_at=checked_at,
            arbeit_event=arbeit_event,
            work_windows=work_windows,
            work_minutes=work_minutes,
            work_mode=work_mode,
            standup_status=standup_status,
            standup_window=standup_window,
        )

        # Signal 2: Official Hamburg legal holiday.
        for ev in holiday_events or []:
            if is_hamburg_legal_holiday(ev, today, tz=tz):
                holiday_name = (ev.get("summary") or "Public holiday").strip()
                return _build_result(
                    status="day_off",
                    is_workday=False,
                    reason="public_holiday",
                    override_event=holiday_name,
                    **common,
                )

        # Signal 3: OOO or non-transparent all-day absence override on either calendar.
        override_label: str | None = None
        for label, ooo_start, ooo_end in ooo_candidates:
            clamped_secs = (min(ooo_end, day_end) - max(ooo_start, day_start)).total_seconds()
            overlaps_arbeit = any(
                ooo_end > a_start and ooo_start < a_end
                for a_start, a_end in merged_arbeit
            )
            overlaps_standup = (
                standup_span is not None
                and ooo_end > standup_span[0]
                and ooo_start < standup_span[1]
            )
            if clamped_secs >= 3 * 3600 or overlaps_arbeit or overlaps_standup:
                override_label = label
                break

        if override_label is None and all_day_override is not None:
            override_label = all_day_override

        if override_label is not None:
            return _build_result(
                status="day_off",
                is_workday=False,
                reason="vacation_override",
                override_event=override_label,
                **common,
            )

        # Signal 4: No timed Arbeit event on personal calendar.
        if not merged_arbeit:
            return _build_result(
                status="day_off",
                is_workday=False,
                reason="no_arbeit_event",
                override_event=None,
                **common,
            )

        # Signal 5: Declined recurring StandUp with zero other work meetings
        # and zero overlapping non-Arbeit timed personal events.
        if standup_status == "declined" and standup_span is not None:
            has_overlapping_personal = any(
                p_end > standup_span[0] and p_start < standup_span[1]
                for p_start, p_end in personal_timed_other
            )
            if not other_work_meetings and not has_overlapping_personal:
                return _build_result(
                    status="day_off",
                    is_workday=False,
                    reason="standup_declined",
                    override_event=standup_label,
                    **common,
                )

        return _build_result(
            status="workday",
            is_workday=True,
            reason="arbeit_scheduled",
            override_event=None,
            **common,
        )


    def evaluate_events(
        events: list[dict],
        today: date,
        tz=None,
        checked_at: int | None = None,
    ) -> dict:
        return evaluate_calendars(
            personal_events=events,
            work_events=[],
            holiday_events=[],
            today=today,
            tz=tz,
            checked_at=checked_at,
            work_enabled=True,
            work_calendar_ok=False,
        )


    def _unknown_result(today_str: str, checked_at: int, reason: str) -> dict:
        return _build_result(
            today_str=today_str,
            checked_at=checked_at,
            status="unknown",
            is_workday=True,
            reason=reason,
            standup_status="unknown",
        )


    def _store_credentials_atomic(creds_path: str, creds) -> None:
        creds_data = {
            "token": creds.token,
            "refresh_token": creds.refresh_token,
            "token_uri": creds.token_uri,
            "client_id": creds.client_id,
            "client_secret": creds.client_secret,
            "scopes": list(creds.scopes) if creds.scopes is not None else None,
            "expiry": creds.expiry.isoformat() if creds.expiry else None,
        }
        write_json_atomic(creds_path, creds_data)


    def _load_valid_creds(store, email: str):
        if not email:
            return None, "missing_credentials"
        try:
            creds = store.get_credential(email)
        except Exception:
            return None, "missing_credentials"
        if creds is None:
            return None, "missing_credentials"
        if not creds.valid:
            if creds.expired and creds.refresh_token:
                try:
                    creds.refresh(GoogleAuthRequest(session=_TimeoutSession(timeout=5.0)))
                    creds_path = store._get_credential_path(email)
                    _store_credentials_atomic(creds_path, creds)
                except Exception:
                    return None, "api_error"
            else:
                return None, "missing_credentials"
        return creds, None


    def _fetch_calendar_events(creds, calendar_id: str, day_start: datetime, day_end: datetime) -> list[dict] | None:
        encoded_id = quote(calendar_id, safe="")
        try:
            resp = requests.get(
                f"https://www.googleapis.com/calendar/v3/calendars/{encoded_id}/events",
                headers={"Authorization": f"Bearer {creds.token}"},
                params={
                    "singleEvents": "true",
                    "timeMin": day_start.isoformat(),
                    "timeMax": day_end.isoformat(),
                    "maxResults": "100",
                    "orderBy": "startTime",
                },
                timeout=5,
            )
            resp.raise_for_status()
            payload = resp.json()
            items = payload.get("items") or []
            if not isinstance(items, list):
                return None
            return items
        except Exception:
            return None


    def check_calendar_workday(
        personal_email: str,
        work_email: str,
        creds_dir: str,
        today: date,
        cache_path: str,
        work_enabled: bool = True,
    ) -> dict:
        tz = get_local_tz()
        now = int(time.time())
        today_str = today.isoformat()

        if not work_enabled or today.isoweekday() in (6, 7):
            result = evaluate_calendars(
                [], [], [], today, tz=tz, checked_at=now, work_enabled=work_enabled
            )
            write_json_atomic(cache_path, result)
            return result

        if not creds_dir or not os.path.isdir(creds_dir):
            result = _unknown_result(today_str, now, "missing_credentials")
            write_json_atomic(cache_path, result)
            return result

        try:
            from auth.credential_store import LocalDirectoryCredentialStore

            store = LocalDirectoryCredentialStore(creds_dir)
        except Exception:
            result = _unknown_result(today_str, now, "missing_credentials")
            write_json_atomic(cache_path, result)
            return result

        personal_creds, personal_err = _load_valid_creds(store, personal_email)
        if personal_creds is None:
            result = _unknown_result(today_str, now, personal_err or "missing_credentials")
            write_json_atomic(cache_path, result)
            return result

        day_start = datetime(today.year, today.month, today.day, 0, 0, 0, tzinfo=tz)
        next_day = today + timedelta(days=1)
        day_end = datetime(next_day.year, next_day.month, next_day.day, 0, 0, 0, tzinfo=tz)

        personal_items = _fetch_calendar_events(personal_creds, "primary", day_start, day_end)
        if personal_items is None:
            result = _unknown_result(today_str, now, "api_error")
            write_json_atomic(cache_path, result)
            return result

        work_items: list[dict] = []
        work_calendar_ok = False
        work_creds = None
        if work_email:
            work_creds, _ = _load_valid_creds(store, work_email)
            if work_creds is not None:
                fetched_work = _fetch_calendar_events(work_creds, "primary", day_start, day_end)
                if fetched_work is not None:
                    work_items = fetched_work
                    work_calendar_ok = True

        holiday_items: list[dict] = []
        if work_creds is not None:
            fetched_holidays = _fetch_calendar_events(
                work_creds, HOLIDAY_CALENDAR_ID, day_start, day_end
            )
            if fetched_holidays is not None:
                holiday_items = fetched_holidays
            else:
                fetched_holidays = _fetch_calendar_events(
                    personal_creds, HOLIDAY_CALENDAR_ID, day_start, day_end
                )
                if fetched_holidays is not None:
                    holiday_items = fetched_holidays
        else:
            fetched_holidays = _fetch_calendar_events(
                personal_creds, HOLIDAY_CALENDAR_ID, day_start, day_end
            )
            if fetched_holidays is not None:
                holiday_items = fetched_holidays

        result = evaluate_calendars(
            personal_events=personal_items,
            work_events=work_items,
            holiday_events=holiday_items,
            today=today,
            tz=tz,
            checked_at=now,
            work_enabled=work_enabled,
            work_calendar_ok=work_calendar_ok,
        )
        write_json_atomic(cache_path, result)
        return result


    def main() -> int:
        if len(sys.argv) == 5:
            personal_email, creds_dir, today_str, cache_path = sys.argv[1:5]
            work_email = ""
        elif len(sys.argv) == 6:
            personal_email, work_email, creds_dir, today_str, cache_path = sys.argv[1:6]
        else:
            sys.stderr.write(
                "Usage: hey-computer-workday.py <personal_email> [work_email] <creds_dir> <YYYY-MM-DD> <cache_path>\n"
            )
            return 2
        today = date.fromisoformat(today_str)
        result = check_calendar_workday(
            personal_email=personal_email,
            work_email=work_email,
            creds_dir=creds_dir,
            today=today,
            cache_path=cache_path,
            work_enabled=True,
        )
        sys.stdout.write(json.dumps(result, ensure_ascii=False) + "\n")
        return 0


    if __name__ == "__main__":
        raise SystemExit(main())
  '';

  checkinGateScript = pkgs.writeText "hey-computer-checkin-gate.py" ''
    import json
    import logging
    import os
    import re
    import sys
    import tempfile
    from datetime import datetime, timedelta
    from zoneinfo import ZoneInfo

    logging.getLogger("auth").setLevel(logging.CRITICAL)

    DAY_PLAN_TAG = "[hey-computer:day-plan:"
    ARBEIT_RE = re.compile(r"^arbeit(?:\b|[\s:–—-]|$)", re.IGNORECASE)
    FOCUS_RE = re.compile(r"^focus:", re.IGNORECASE)
    UNTICKED_RE = re.compile(r"^\s*[-*]\s+\[\s\]\s+(.+?)\s*$")
    CHECKBOX_PREFIX_RE = re.compile(r"^\s*[-*]\s+\[[ xX]\]\s+")


    def get_local_tz():
        tz_name = os.environ.get("WORKDAY_TZ") or os.environ.get("TZ") or "Europe/Berlin"
        try:
            return ZoneInfo(tz_name)
        except Exception:
            return datetime.now().astimezone().tzinfo


    def _parse_iso_dt(raw: str, tz) -> datetime:
        dt = datetime.fromisoformat(raw.replace("Z", "+00:00"))
        if dt.tzinfo is None:
            return dt.replace(tzinfo=tz)
        return dt.astimezone(tz)


    def _is_declined_by_self(event: dict) -> bool:
        for att in event.get("attendees") or []:
            if isinstance(att, dict) and att.get("self") is True and att.get("responseStatus") == "declined":
                return True
        return False


    def _write_json_atomic(path: str, payload: dict) -> None:
        parent = os.path.dirname(path) or "."
        os.makedirs(parent, mode=0o700, exist_ok=True)
        fd, tmp_path = tempfile.mkstemp(dir=parent, prefix=".tmp-checkin-")
        try:
            os.chmod(tmp_path, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                json.dump(payload, fh, ensure_ascii=False)
                fh.write("\n")
            os.replace(tmp_path, path)
        except Exception:
            try:
                os.unlink(tmp_path)
            except OSError:
                pass
            raise


    def extract_excluded_event_ids(plan_data: dict) -> set[str]:
        raw = plan_data.get("calendar_event_ids") if isinstance(plan_data, dict) else None
        ids: set[str] = set()
        if isinstance(raw, list):
            for entry in raw:
                if isinstance(entry, str) and entry.strip():
                    ids.add(entry.strip())
                elif isinstance(entry, dict):
                    for key in ("event_id", "id"):
                        val = entry.get(key)
                        if isinstance(val, str) and val.strip():
                            ids.add(val.strip())
        elif isinstance(raw, dict):
            for val in raw.values():
                if isinstance(val, str) and val.strip():
                    ids.add(val.strip())
                elif isinstance(val, dict):
                    for key in ("event_id", "id"):
                        nested = val.get(key)
                        if isinstance(nested, str) and nested.strip():
                            ids.add(nested.strip())
        return ids


    def is_live_meeting_event(
        event: dict,
        now: datetime,
        tz,
        excluded_event_ids: set[str],
    ) -> str | None:
        if not isinstance(event, dict):
            return None
        if event.get("status") == "cancelled":
            return None
        if _is_declined_by_self(event):
            return None
        if (event.get("transparency") or "opaque").strip().lower() == "transparent":
            return None
        if (event.get("eventType") or "default") == "workingLocation":
            return None

        start = event.get("start") or {}
        end = event.get("end") or {}
        if "dateTime" not in start:
            return None

        try:
            ev_start = _parse_iso_dt(start["dateTime"], tz)
            ev_end = (
                _parse_iso_dt(end["dateTime"], tz)
                if "dateTime" in end
                else ev_start
            )
        except (TypeError, ValueError):
            return None

        if not (ev_start <= now < ev_end):
            return None

        ev_id = event.get("id")
        if isinstance(ev_id, str) and ev_id.strip() in excluded_event_ids:
            return None

        summary = (event.get("summary") or "").strip()
        desc = event.get("description") or ""
        if summary and ARBEIT_RE.match(summary):
            return None
        if summary and FOCUS_RE.match(summary):
            return None
        if DAY_PLAN_TAG in desc:
            return None

        return summary or "Meeting"


    def find_live_meeting(
        personal_events: list[dict],
        work_events: list[dict],
        now: datetime,
        tz,
        excluded_event_ids: set[str] | None = None,
    ) -> str | None:
        excluded = excluded_event_ids or set()
        for ev in list(work_events or []) + list(personal_events or []):
            matched = is_live_meeting_event(ev, now, tz, excluded)
            if matched is not None:
                return matched
        return None


    def _normalize_task_text(text: str) -> str:
        stripped = CHECKBOX_PREFIX_RE.sub("", text).strip()
        return re.sub(r"\s+", " ", stripped).lower()


    def _clean_task_display(item) -> str:
        if isinstance(item, str):
            raw = item
        elif isinstance(item, dict):
            raw = item.get("text") or item.get("title") or ""
        else:
            raw = ""
        return CHECKBOX_PREFIX_RE.sub("", str(raw)).strip()


    def find_remaining_planned_items(
        planned_items: list,
        daily_note_text: str | None,
    ) -> list[str]:
        cleaned: list[str] = []
        for item in planned_items or []:
            text = _clean_task_display(item)
            if text:
                cleaned.append(text)
        if not cleaned:
            return []
        if daily_note_text is None:
            return cleaned

        unticked_norms: list[str] = []
        for line in daily_note_text.splitlines():
            m = UNTICKED_RE.match(line)
            if m:
                norm = _normalize_task_text(m.group(1))
                if norm:
                    unticked_norms.append(norm)

        unticked_set = set(unticked_norms)
        remaining: list[str] = []
        for item in cleaned:
            norm_item = _normalize_task_text(item)
            if not norm_item:
                continue
            if norm_item in unticked_set or any(norm_item in u for u in unticked_norms):
                remaining.append(item)
        return remaining


    def evaluate_checkin_gate(
        plan_data: dict,
        daily_note_text: str | None,
        personal_events: list[dict],
        work_events: list[dict],
        now: datetime,
        tz=None,
        skip_meeting_check: bool = False,
    ) -> dict:
        if tz is None:
            tz = get_local_tz()
        if not skip_meeting_check:
            excluded = extract_excluded_event_ids(plan_data)
            meeting = find_live_meeting(personal_events, work_events, now, tz, excluded)
            if meeting is not None:
                return {
                    "action": "defer",
                    "reason": "in_meeting",
                    "meeting": meeting,
                    "remaining_planned_items": [],
                }

        remaining = find_remaining_planned_items(
            plan_data.get("planned_items") or [],
            daily_note_text,
        )
        if not remaining:
            return {
                "action": "skip",
                "reason": "all_planned_done",
                "meeting": None,
                "remaining_planned_items": [],
            }
        return {
            "action": "run",
            "reason": "remaining_items",
            "meeting": None,
            "remaining_planned_items": remaining,
        }


    def _load_valid_creds(store, email: str):
        if not email:
            return None
        try:
            creds = store.get_credential(email)
        except Exception:
            return None
        if creds is None:
            return None
        if not creds.valid:
            if creds.expired and creds.refresh_token:
                try:
                    import requests
                    from google.auth.transport.requests import Request as GoogleAuthRequest

                    class _TimeoutSession(requests.Session):
                        def __init__(self, timeout: float = 5.0) -> None:
                            super().__init__()
                            self._timeout = timeout

                        def request(self, *args, **kwargs):
                            kwargs.setdefault("timeout", self._timeout)
                            return super().request(*args, **kwargs)

                    creds.refresh(GoogleAuthRequest(session=_TimeoutSession(timeout=5.0)))
                    creds_path = store._get_credential_path(email)
                    _write_json_atomic(
                        creds_path,
                        {
                            "token": creds.token,
                            "refresh_token": creds.refresh_token,
                            "token_uri": creds.token_uri,
                            "client_id": creds.client_id,
                            "client_secret": creds.client_secret,
                            "scopes": list(creds.scopes) if creds.scopes is not None else None,
                            "expiry": creds.expiry.isoformat() if creds.expiry else None,
                        },
                    )
                except Exception:
                    return None
            else:
                return None
        return creds


    def _fetch_primary_events(creds, day_start: datetime, day_end: datetime) -> list[dict]:
        if creds is None:
            return []
        try:
            import requests

            resp = requests.get(
                "https://www.googleapis.com/calendar/v3/calendars/primary/events",
                headers={"Authorization": f"Bearer {creds.token}"},
                params={
                    "singleEvents": "true",
                    "timeMin": day_start.isoformat(),
                    "timeMax": day_end.isoformat(),
                    "maxResults": "100",
                    "orderBy": "startTime",
                },
                timeout=5,
            )
            resp.raise_for_status()
            items = resp.json().get("items") or []
            return items if isinstance(items, list) else []
        except Exception:
            return []


    def main() -> int:
        if len(sys.argv) != 7:
            sys.stderr.write(
                "Usage: hey-computer-checkin-gate.py <personal_email> <work_email> <creds_dir> <plan_file> <daily_note_path> <skip_meeting_check>\n"
            )
            return 2

        personal_email, work_email, creds_dir, plan_file, daily_note_path, skip_flag = sys.argv[1:7]
        skip_meeting_check = skip_flag == "1"
        tz = get_local_tz()
        now_override = os.environ.get("CHECKIN_NOW_ISO", "").strip()
        now = _parse_iso_dt(now_override, tz) if now_override else datetime.now(tz)

        try:
            with open(plan_file, "r", encoding="utf-8") as fh:
                plan_data = json.load(fh)
            if not isinstance(plan_data, dict):
                plan_data = {}
        except Exception:
            sys.stdout.write(
                json.dumps(
                    {
                        "action": "skip",
                        "reason": "missing_plan",
                        "meeting": None,
                        "remaining_planned_items": [],
                    }
                )
                + "\n"
            )
            return 0

        daily_note_text: str | None = None
        if daily_note_path and os.path.isfile(daily_note_path):
            try:
                with open(daily_note_path, "r", encoding="utf-8") as fh:
                    daily_note_text = fh.read()
            except Exception:
                daily_note_text = None

        personal_events: list[dict] = []
        work_events: list[dict] = []
        if not skip_meeting_check and creds_dir and os.path.isdir(creds_dir):
            try:
                from auth.credential_store import LocalDirectoryCredentialStore

                store = LocalDirectoryCredentialStore(creds_dir)
                day_start = datetime(now.year, now.month, now.day, 0, 0, 0, tzinfo=tz)
                day_end = day_start + timedelta(days=1)
                if work_email:
                    work_events = _fetch_primary_events(
                        _load_valid_creds(store, work_email), day_start, day_end
                    )
                if personal_email:
                    personal_events = _fetch_primary_events(
                        _load_valid_creds(store, personal_email), day_start, day_end
                    )
            except Exception:
                pass

        result = evaluate_checkin_gate(
            plan_data=plan_data,
            daily_note_text=daily_note_text,
            personal_events=personal_events,
            work_events=work_events,
            now=now,
            tz=tz,
            skip_meeting_check=skip_meeting_check,
        )
        sys.stdout.write(json.dumps(result, ensure_ascii=False) + "\n")
        return 0


    if __name__ == "__main__":
        raise SystemExit(main())
  '';

  morningDigestPromptFile =
    pkgs.writeText "morning-digest-prompt.txt" hcCfg.proactive.prompts.morningDigest;

  preDailyPromptFile =
    pkgs.writeText "pre-daily-prompt.txt" hcCfg.proactive.prompts.preDaily;

  tornqvistMonthlyPromptFile =
    pkgs.writeText "tornqvist-monthly-prompt.txt" (hcCfg.proactive.prompts.tornqvistMonthly or "");

  preMeetingPromptFile =
    pkgs.writeText "pre-meeting-prompt.txt" (hcCfg.proactive.prompts.preMeeting or "");

  eveningWrapupPromptFile =
    pkgs.writeText "evening-wrapup-prompt.txt" (hcCfg.proactive.prompts.eveningWrapup or "");

  preMeetingCheckScript = pkgs.writeText "hey-computer-pre-meeting.py" ''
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
  '';

  eveningWrapupCollectScript = pkgs.writeText "hey-computer-evening-collect.py" ''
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


    def parse_top_tasks(text: str) -> tuple[list[str], list[str], set[str], list[str]]:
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
        in_top = True
        last_parent = None
        for ln in lines[idx:]:
            if ln.startswith("## "):
                in_top = False
                sections.append(ln.strip())
                continue
            if not in_top:
                continue
            m = CHECKBOX_RE.match(ln)
            if not m:
                continue
            indent, state, body = m.group(1), m.group(2).lower(), m.group(3).strip()
            if not indent:
                last_parent = body
            if state == "x":
                if indent and last_parent:
                    completed.append(f"{last_parent} > {body}")
                else:
                    completed.append(body)
            else:
                unticked.append(body)
                unticked_norm.add(re.sub(r"\s+", " ", body.lower()))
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

        roots_env = os.environ.get("HEY_COMPUTER_GIT_ROOTS", "").strip()
        if roots_env:
            roots = [r for r in roots_env.split(":") if r]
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
                    completed_today, unticked_today, unticked_norm, sections = parse_top_tasks(fh.read())
            except Exception:
                pass

        prior_unticked_norm = set()
        if journal_dir and os.path.isdir(journal_dir):
            prior_files = sorted(
                fn for fn in os.listdir(journal_dir)
                if re.match(r"^\d{4}-\d{2}-\d{2}\.md$", fn) and fn < f"{target_date}.md"
            )
            if prior_files:
                try:
                    with open(os.path.join(journal_dir, prior_files[-1]), "r", encoding="utf-8") as fh:
                        _c, _u, prior_unticked_norm, _s = parse_top_tasks(fh.read())
                except Exception:
                    pass

        roter_faden = "none"
        plan_completed = []
        plan_remaining = []
        plan_norm_set = set()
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
                        norm = txt.lower()
                        plan_norm_set.add(norm)
                        if norm in unticked_norm or any(norm in u for u in unticked_norm):
                            plan_remaining.append(txt)
                        else:
                            plan_completed.append(txt)
            except Exception:
                pass

        added_today_open = []
        backlog_count = 0
        for item in unticked_today:
            norm = re.sub(r"\s+", " ", item.lower())
            if norm in plan_norm_set or any(pn in norm for pn in plan_norm_set):
                continue
            if norm not in prior_unticked_norm:
                added_today_open.append(item)
            else:
                backlog_count += 1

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
            f"has_evening_wrapup: {'true' if '## Evening Wrap-Up' in sections else 'false'}",
            f"roter_faden: {roter_faden}",
            f"commit_count: {commit_count}",
            f"recall_count: {recall_count}",
            f"backlog_open_count: {backlog_count}",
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
        if added_today_open:
            lines.append("added_today_open:")
            lines.extend(f"- {a}" for a in added_today_open[:25])

        sys.stdout.write("\n".join(lines) + "\n")
        return 0


    if __name__ == "__main__":
        raise SystemExit(main())
  '';

  eveningWrapupWriteScript = pkgs.writeText "hey-computer-evening-write.py" ''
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
    H2_WRAPUP_RE = re.compile(r"^## Evening Wrap-Up[ \t]*$")
    H2_ANY_RE = re.compile(r"^##\s+")
    TOP_CHECKBOX_RE = re.compile(r"^([ \t]*)- \[([ xX])\]")


    def sanitize_wrapup_body(raw: str) -> str:
        lines = raw.replace("\r\n", "\n").splitlines()
        while lines and not lines[0].strip():
            lines.pop(0)
        if lines and H2_WRAPUP_RE.match(lines[0]):
            lines.pop(0)
        while lines and not lines[0].strip():
            lines.pop(0)
        while lines and not lines[-1].strip():
            lines.pop()
        if not lines:
            raise ValueError("Refusing to write empty Evening Wrap-Up body")
        cleaned = [CHECKBOX_LINE_RE.sub(r"\1- ", ln) for ln in lines]
        return "## Evening Wrap-Up\n\n" + "\n".join(cleaned)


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
            if ln.startswith("## "):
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
                if H2_WRAPUP_RE.match(raw):
                    start = i
            elif H2_ANY_RE.match(raw):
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
            header = f"---\njournal: Journal\njournal-date: {args.date}\n---\n"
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
  '';
in {
  hey-computer-proactive = helpers.mkScript {
    name = "hey-computer-proactive";
    runtimeInputs =
      [
        pkgs.coreutils
        pkgs.curl
        pkgs.dbus
        pkgs.git
        pkgs.gnugrep
        pkgs.hyprland
        pkgs.iproute2
        pkgs.jq
        pkgs.libnotify
        pkgs.procps
      ]
      ++ lib.optional hasGolazo pkgs.golazo;
    text =
      # bash
      ''
                STATE_DIR="''${XDG_STATE_HOME:-$HOME/.local/state}/hey-computer/proactive"
                CONFIG_FILE="''${XDG_CONFIG_HOME:-$HOME/.config}/hey-computer/locations.json"
                FAIL_LOG="$STATE_DIR/failures.log"
                WEATHER_HISTORY="$STATE_DIR/weather-history.json"
                WEATHER_GEOCACHE="$STATE_DIR/weather-geocache.json"
                WORKDAY_CACHE="$STATE_DIR/workday.json"
                DEFAULT_WEATHER_CITY=${lib.escapeShellArg defaultCity}
                DEFAULT_WEATHER_LAT=${lib.escapeShellArg defaultLat}
                DEFAULT_WEATHER_LON=${lib.escapeShellArg defaultLon}
                WORK_ENABLED=${lib.escapeShellArg (
          if workEnabled
          then "1"
          else "0"
        )}
                PERSONAL_GOOGLE_EMAIL=${lib.escapeShellArg personalGoogleEmail}
                WORK_GOOGLE_EMAIL=${lib.escapeShellArg (
          if workEnabled
          then workGoogleEmail
          else ""
        )}
                GOOGLE_CREDS_DIR=${lib.escapeShellArg googleCredsDir}
                DEFAULT_VAULT_DIR=${lib.escapeShellArg vaultDir}
                VAULT_DIR="''${HEY_COMPUTER_VAULT_DIR:-$DEFAULT_VAULT_DIR}"
                DEFAULT_HEY_COMPUTER_BIN=${lib.escapeShellArg heyComputer}
                HEY_COMPUTER_BIN="''${HEY_COMPUTER_BIN:-$DEFAULT_HEY_COMPUTER_BIN}"
                WORKDAY_TTL_SECS=1800
                WORKDAY_UNKNOWN_TTL_SECS=120
                ALERT_COOLDOWN_SECS=14400 # 4 hours
                MATCHDAY_CACHE="$STATE_DIR/matchday.json"
                GOLAZO_ENABLED=${lib.escapeShellArg (
          if hasGolazo
          then "1"
          else "0"
        )}
                DEFAULT_GOLAZO_BIN=${lib.escapeShellArg (
          if hasGolazo
          then lib.getExe' pkgs.golazo "golazo"
          else ""
        )}
                GOLAZO_BIN="''${GOLAZO_BIN:-$DEFAULT_GOLAZO_BIN}"
                MATCHDAY_TZ="''${MATCHDAY_TZ:-Europe/Berlin}"
                MATCHDAY_TTL_SECS=1800
                MATCHDAY_LIVE_TTL_SECS=120
                MATCHDAY_UNAVAILABLE_TTL_SECS=300
                DEFAULT_NEWSBOAT_CTL_BIN=${lib.escapeShellArg (toString scripts.newsboat-ctl)}
                NEWSBOAT_CTL_BIN="''${NEWSBOAT_CTL_BIN:-$DEFAULT_NEWSBOAT_CTL_BIN}"
                NEWS_SEEN="$STATE_DIR/news-seen.json"
                DEFAULT_AOTD_BIN=${lib.escapeShellArg (toString scripts.random-album-of-the-day)}
                AOTD_BIN="''${AOTD_BIN:-$DEFAULT_AOTD_BIN}"
                TORNQVIST_STATE="$STATE_DIR/tornqvist-seasonal.json"
                DEFAULT_TORNQVIST_BIN=${lib.escapeShellArg (toString scripts.tornqvist-seasonal)}
                TORNQVIST_BIN="''${TORNQVIST_BIN:-$DEFAULT_TORNQVIST_BIN}"
                GCAL_CACHE_FILE="''${HEY_COMPUTER_GCAL_CACHE_FILE:-''${XDG_RUNTIME_DIR:-/tmp}/waybar-gcal/events.tsv}"
                PRE_MEETING_SEEN="$STATE_DIR/pre-meeting-seen.json"
                PRE_DAILY_ENABLED=${lib.escapeShellArg (
          if preDailyEnabled
          then "1"
          else "0"
        )}
                PRE_MEETING_LOOKAHEAD_MIN_SECS=${lib.escapeShellArg preMeetingLookaheadMin}
                PRE_MEETING_LOOKAHEAD_MAX_SECS=${lib.escapeShellArg preMeetingLookaheadMax}
                EVENING_STATE="$STATE_DIR/evening-wrapup.json"
                EVENING_DEFAULT_TIME=${lib.escapeShellArg eveningDefaultTime}
                EVENING_LEAD_MINUTES=${lib.escapeShellArg eveningLeadMinutes}
                EVENING_EARLIEST_TIME=${lib.escapeShellArg eveningEarliestTime}
                EVENING_LATEST_TIME=${lib.escapeShellArg eveningLatestTime}

                install -d -m 700 "$STATE_DIR"

                write_json_atomic() {
                  local target="$1"
                  local content="$2"
                  local tmp
                  tmp=$(mktemp "$STATE_DIR/.tmp.XXXXXX") || return 1
                  chmod 600 "$tmp"
                  if printf '%s\n' "$content" > "$tmp" && mv -f "$tmp" "$target"; then
                    return 0
                  fi
                  rm -f "$tmp"
                  return 1
                }

                log_failure() {
                  local check="$1"
                  local msg="$2"
                  local ts
                  ts=$(date -Iseconds)
                  printf '%s [%s] %s\n' "$ts" "$check" "$msg" >> "$FAIL_LOG"

                  local stamp="$STATE_DIR/last-alert-$check"
                  local now last=0
                  now=$(date +%s)
                  if [ -f "$stamp" ]; then
                    last=$(cat "$stamp" 2>/dev/null || printf '0')
                  fi
                  if [ $((now - last)) -ge "$ALERT_COOLDOWN_SECS" ]; then
                    printf '%s\n' "$now" > "$stamp"
                    notify-send -e --app-name=hey-computer --urgency=normal \
                      "Proactive check failed ($check)" "$msg" >/dev/null 2>&1 || true
                  fi
                }

                session_unlocked() {
                  if pgrep -x hyprlock >/dev/null 2>&1; then
                    return 1
                  fi
                  dbus-send --print-reply --dest=org.freedesktop.secrets \
                    /org/freedesktop/secrets/aliases/default \
                    org.freedesktop.DBus.Properties.Get \
                    string:org.freedesktop.Secret.Collection \
                    string:Locked 2>/dev/null | grep -q "boolean false"
                }

                use_live_hyprland_instance() {
                  local instances sig
                  instances=$(hyprctl instances -j 2>/dev/null) || return 0
                  sig=$(jq -r --arg sig "''${HYPRLAND_INSTANCE_SIGNATURE:-}" --arg wl "''${WAYLAND_DISPLAY:-}" \
                    '(map(select(.instance == $sig)) + map(select(.wl_socket == $wl)) + .)[0].instance // empty' <<<"$instances" 2>/dev/null || true)
                  if [ -n "$sig" ]; then
                    export HYPRLAND_INSTANCE_SIGNATURE="$sig"
                  fi
                }

                network_online() {
                  ip -4 route show default 2>/dev/null | grep -q '^default ' \
                    || ip -6 route show default 2>/dev/null | grep -q '^default '
                }

                daemon_ready() {
                  local status_json agent
                  status_json=$(${heyComputer} status --json 2>/dev/null) || return 1
                  agent=$(jq -r '.agent // "down"' <<<"$status_json" 2>/dev/null || printf 'down')
                  [ "$agent" != "down" ] && [ "$agent" != "locked" ]
                }

                classify_location() {
                  use_live_hyprland_instance
                  local monitors_json="" ips="" gateways="" rules_json='{"work":{"monitors":["LS27D70xE","HK2YA02261"]},"home":{"monitors":["27GL850","912NTVSCD959"]}}'
                  monitors_json=$(hyprctl monitors -j 2>/dev/null || printf '[]')
                  ips=$(ip -4 -o addr show scope global 2>/dev/null | jq -Rsc 'split("\n") | map(select(length > 0))' || printf '[]')
                  gateways=$(ip -4 route show default 2>/dev/null | jq -Rsc 'split("\n") | map(select(length > 0))' || printf '[]')

                  if [ -f "$CONFIG_FILE" ]; then
                    rules_json=$(jq -c --argjson base "$rules_json" '$base * .' "$CONFIG_FILE" 2>/dev/null || printf '%s' "$rules_json")
                  fi

                  jq -rn \
                    --argjson rules "$rules_json" \
                    --argjson monitors "$monitors_json" \
                    --argjson ips "$ips" \
                    --argjson gateways "$gateways" '
                    def any_match($haystacks; $needles):
                      ($needles // []) as $ns |
                      if ($ns | length) == 0 then false
                      else any($haystacks[]; . as $h | any($ns[]; . as $n | ($n | length) > 0 and ($h | ascii_downcase | contains($n | ascii_downcase))))
                      end;
                    ($monitors | map([.name, .description, .make, .model, .serial] | map(select(. != null)) | join(" "))) as $mon_strs |
                    if (any_match($ips; $rules.work.ip_prefixes) or any_match($gateways; $rules.work.gateways) or any_match($mon_strs; $rules.work.monitors)) then
                      "work"
                    elif (any_match($ips; $rules.home.ip_prefixes) or any_match($gateways; $rules.home.gateways) or any_match($mon_strs; $rules.home.monitors)) then
                      "home"
                    else
                      "other"
                    end
                  ' 2>/dev/null || printf 'other\n'
                }

                run_and_wait_task() {
                  local check="$1"
                  local stamp="$2"
                  local today="$3"
                  local prompt="$4"
                  local task_id task_json status err_msg deadline

                  if ! task_id=$(${heyComputer} ask --background --profile deep --suppress-token HEARTBEAT_OK "$prompt" 2>/dev/null) \
                    || ! [[ "$task_id" =~ ^[0-9]+$ ]]; then
                    log_failure "$check" "failed to submit $check task to hey-computer."
                    return 1
                  fi

                  # Wait up to 20 minutes for the queued/running background task to
                  # reach a terminal status so `.last` is only stamped on real success
                  # and execution errors (such as LimitReached) land in failures.log.
                  deadline=$(( $(date +%s) + 1200 ))
                  while [ "$(date +%s)" -lt "$deadline" ]; do
                    sleep 2
                    if ! task_json=$(${heyComputer} tasks show "$task_id" --json 2>/dev/null); then
                      continue
                    fi
                    status=$(jq -r '.status // ""' <<<"$task_json" 2>/dev/null || true)
                    case "$status" in
                    completed|suppressed)
                      printf '%s\n' "$today" > "$stamp"
                      return 0
                      ;;
                    failed|cancelled)
                      err_msg=$(jq -r '.error_message // .fail_reason // "task failed"' <<<"$task_json" 2>/dev/null || printf 'task failed')
                      log_failure "$check" "task #$task_id $status: $err_msg"
                      return 1
                      ;;
                    esac
                  done

                  log_failure "$check" "timed out waiting for background task #$task_id"
                  return 1
                }

                resolve_weather_coords() {
                  local loc="$1"
                  local city="$DEFAULT_WEATHER_CITY"
                  local lat="$DEFAULT_WEATHER_LAT"
                  local lon="$DEFAULT_WEATHER_LON"
                  local cfg_city="" cfg_lat="" cfg_lon=""

                  if [ -f "$CONFIG_FILE" ]; then
                    local cfg_lines=()
                    mapfile -t cfg_lines < <(
                      jq -r --arg loc "$loc" '
                        (.[$loc] // {}) as $e |
                        (if ($e.city | type) == "string" then $e.city else "" end),
                        (if ($e.latitude | type) == "number" then ($e.latitude | tostring) else "" end),
                        (if ($e.longitude | type) == "number" then ($e.longitude | tostring) else "" end)
                      ' "$CONFIG_FILE" 2>/dev/null || true
                    )
                    cfg_city="''${cfg_lines[0]:-}"
                    cfg_lat="''${cfg_lines[1]:-}"
                    cfg_lon="''${cfg_lines[2]:-}"
                  fi

                  if [ -n "$cfg_lat" ] && [ -n "$cfg_lon" ]; then
                    lat="$cfg_lat"
                    lon="$cfg_lon"
                    if [ -n "$cfg_city" ]; then
                      city="$cfg_city"
                    fi
                  elif [ -n "$cfg_city" ]; then
                    if [ "''${cfg_city,,}" = "''${DEFAULT_WEATHER_CITY,,}" ]; then
                      city="$cfg_city"
                    else
                      local city_key="''${cfg_city,,}"
                      local cached=()
                      if [ -f "$WEATHER_GEOCACHE" ]; then
                        mapfile -t cached < <(
                          jq -r --arg k "$city_key" '
                            .[$k] | select(type == "object" and (.lat | type) == "number" and (.lon | type) == "number") |
                            (.lat | tostring), (.lon | tostring)
                          ' "$WEATHER_GEOCACHE" 2>/dev/null || true
                        )
                      fi
                      if [ -n "''${cached[0]:-}" ] && [ -n "''${cached[1]:-}" ]; then
                        city="$cfg_city"
                        lat="''${cached[0]}"
                        lon="''${cached[1]}"
                      else
                        local geo_resp="" geo_lines=()
                        if geo_resp=$(curl -fsSL --connect-timeout 3 --max-time 5 --get \
                          --data-urlencode "name=$cfg_city" \
                          --data-urlencode "count=1" \
                          --data-urlencode "language=en" \
                          --data-urlencode "format=json" \
                          "https://geocoding-api.open-meteo.com/v1/search" 2>/dev/null); then
                          mapfile -t geo_lines < <(
                            jq -r '
                              (.results[0] // empty) |
                              select((.latitude | type) == "number" and (.longitude | type) == "number") |
                              (.latitude | tostring), (.longitude | tostring)
                            ' <<<"$geo_resp" 2>/dev/null || true
                          )
                        fi
                        if [ -n "''${geo_lines[0]:-}" ] && [ -n "''${geo_lines[1]:-}" ]; then
                          city="$cfg_city"
                          lat="''${geo_lines[0]}"
                          lon="''${geo_lines[1]}"
                          local existing_cache="{}" updated_cache=""
                          if [ -f "$WEATHER_GEOCACHE" ]; then
                            existing_cache=$(jq -c 'if type == "object" then . else {} end' "$WEATHER_GEOCACHE" 2>/dev/null || printf '{}')
                          fi
                          if updated_cache=$(jq -c --arg k "$city_key" --arg city "$city" --argjson lat "$lat" --argjson lon "$lon" \
                            '. + {($k): {city: $city, lat: $lat, lon: $lon}}' <<<"$existing_cache" 2>/dev/null); then
                            write_json_atomic "$WEATHER_GEOCACHE" "$updated_cache" || true
                          fi
                        fi
                      fi
                    fi
                  fi

                  jq -cn --arg city "$city" --argjson lat "$lat" --argjson lon "$lon" \
                    '{city: $city, lat: $lat, lon: $lon}'
                }

                fetch_weather_snapshot() {
                  local today="$1"
                  local coords_json="$2"
                  local city lat lon api_json
                  city=$(jq -r '.city' <<<"$coords_json")
                  lat=$(jq -r '.lat' <<<"$coords_json")
                  lon=$(jq -r '.lon' <<<"$coords_json")

                  api_json=$(curl -fsSL --connect-timeout 3 --max-time 5 --get \
                    --data-urlencode "latitude=$lat" \
                    --data-urlencode "longitude=$lon" \
                    --data-urlencode "daily=weather_code,temperature_2m_max,temperature_2m_min,apparent_temperature_max,apparent_temperature_min,precipitation_sum,precipitation_probability_max,wind_gusts_10m_max,sunrise,sunset" \
                    --data-urlencode "timezone=auto" \
                    --data-urlencode "forecast_days=1" \
                    "https://api.open-meteo.com/v1/forecast" 2>/dev/null) || return 1

                  jq -c --arg today "$today" --arg city "$city" --argjson lat "$lat" --argjson lon "$lon" '
                    def wmo_bucket($c):
                      if ($c == 0 or $c == 1) then "clear"
                      elif $c == 2 then "partly_cloudy"
                      elif $c == 3 then "overcast"
                      elif ($c == 45 or $c == 48) then "fog"
                      elif ($c == 51 or $c == 53 or $c == 55) then "drizzle"
                      elif ($c == 56 or $c == 57 or $c == 66 or $c == 67) then "freezing_rain"
                      elif ($c == 61 or $c == 63 or $c == 80 or $c == 81) then "rain"
                      elif ($c == 65 or $c == 82) then "heavy_rain"
                      elif ($c == 71 or $c == 73 or $c == 75 or $c == 77 or $c == 85 or $c == 86) then "snow"
                      elif ($c == 95 or $c == 96 or $c == 99) then "thunderstorm"
                      else "unknown"
                      end;
                    def wmo_label($c):
                      if $c == 0 then "clear sky"
                      elif $c == 1 then "mainly clear"
                      elif $c == 2 then "partly cloudy"
                      elif $c == 3 then "overcast"
                      elif $c == 45 then "fog"
                      elif $c == 48 then "rime fog"
                      elif $c == 51 then "light drizzle"
                      elif $c == 53 then "drizzle"
                      elif $c == 55 then "dense drizzle"
                      elif ($c == 56 or $c == 57) then "freezing drizzle"
                      elif $c == 61 then "light rain"
                      elif $c == 63 then "rain"
                      elif $c == 65 then "heavy rain"
                      elif ($c == 66 or $c == 67) then "freezing rain"
                      elif $c == 71 then "light snow"
                      elif $c == 73 then "snow"
                      elif $c == 75 then "heavy snow"
                      elif $c == 77 then "snow grains"
                      elif $c == 80 then "light showers"
                      elif $c == 81 then "rain showers"
                      elif $c == 82 then "heavy showers"
                      elif $c == 85 then "snow showers"
                      elif $c == 86 then "heavy snow showers"
                      elif $c == 95 then "thunderstorm"
                      elif ($c == 96 or $c == 99) then "thunderstorm with hail"
                      else "mixed conditions"
                      end;
                    .daily as $d |
                    select(
                      ($d | type) == "object"
                      and (($d.weather_code[0] // null) | type) == "number"
                      and (($d.temperature_2m_max[0] // null) | type) == "number"
                      and (($d.temperature_2m_min[0] // null) | type) == "number"
                    ) |
                    ($d.weather_code[0] | floor) as $code |
                    {
                      date: $today,
                      city: $city,
                      lat: $lat,
                      lon: $lon,
                      weather_code: $code,
                      condition: wmo_bucket($code),
                      condition_label: wmo_label($code),
                      temp_max: $d.temperature_2m_max[0],
                      temp_min: $d.temperature_2m_min[0],
                      feels_max: ($d.apparent_temperature_max[0] // $d.temperature_2m_max[0]),
                      feels_min: ($d.apparent_temperature_min[0] // $d.temperature_2m_min[0]),
                      precip_mm: ($d.precipitation_sum[0] // 0),
                      precip_prob_pct: ($d.precipitation_probability_max[0] // 0),
                      wind_gust_kmh: ($d.wind_gusts_10m_max[0] // 0),
                      sunrise: (($d.sunrise[0] // "") | split("T")[1] // .),
                      sunset: (($d.sunset[0] // "") | split("T")[1] // .)
                    }
                  ' <<<"$api_json" 2>/dev/null
                }

                evaluate_weather_delta() {
                  local history_json="$1"
                  local today="$2"
                  local yesterday="$3"

                  jq -r --arg today "$today" --arg yesterday "$yesterday" '
                    def wmo_bucket($c):
                      if ($c == 0 or $c == 1) then "clear"
                      elif $c == 2 then "partly_cloudy"
                      elif $c == 3 then "overcast"
                      elif ($c == 45 or $c == 48) then "fog"
                      elif ($c == 51 or $c == 53 or $c == 55) then "drizzle"
                      elif ($c == 56 or $c == 57 or $c == 66 or $c == 67) then "freezing_rain"
                      elif ($c == 61 or $c == 63 or $c == 80 or $c == 81) then "rain"
                      elif ($c == 65 or $c == 82) then "heavy_rain"
                      elif ($c == 71 or $c == 73 or $c == 75 or $c == 77 or $c == 85 or $c == 86) then "snow"
                      elif ($c == 95 or $c == 96 or $c == 99) then "thunderstorm"
                      else "unknown"
                      end;
                    def round1: ((. * 10) | round) / 10;
                    def round2: ((. * 100) | round) / 100;
                    def signed1: round1 | if . > 0 then "+\(.)" else "\(.)" end;
                    def fmt_day($s):
                      ($s.condition_label // (wmo_bucket($s.weather_code // -1) | gsub("_"; " "))) as $cond |
                      "\($cond), \($s.temp_min | round1)..\($s.temp_max | round1)°C (feels \($s.feels_min | round1)..\($s.feels_max | round1)°C), precip \($s.precip_mm | round1) mm (\($s.precip_prob_pct | round)%), gusts \($s.wind_gust_kmh | round1) km/h"
                      + (if (($s.sunrise // "") != "" and ($s.sunset // "") != "") then ", sun \($s.sunrise)–\($s.sunset)" else "" end);

                    (.[$today] // null) as $t |
                    (.[$yesterday] // null) as $y |

                    if $t == null then
                      "weather_status: unavailable\nweather_instruction: Weather data is unavailable — OMIT weather completely (do not mention forecasts, temperatures, sky conditions, or that weather is unavailable)."
                    elif $y == null then
                      "weather_status: changed\n"
                      + "weather_city: \($t.city // "unknown")\n"
                      + "weather_today: \(fmt_day($t))\n"
                      + "weather_yesterday: none (no prior day recorded)\n"
                      + "weather_delta: no baseline recorded for yesterday"
                    else
                      (wmo_bucket($t.weather_code // -1)) as $tb |
                      (wmo_bucket($y.weather_code // -1)) as $yb |
                      (($t.lat - $y.lat) | round2 | fabs) as $lat_d |
                      (($t.lon - $y.lon) | round2 | fabs) as $lon_d |
                      ((($t.city // "") | ascii_downcase) != (($y.city // "") | ascii_downcase)) as $city_changed |
                      (($t.precip_mm >= 1.0) or ($t.precip_prob_pct >= 40)) as $t_wet |
                      (($y.precip_mm >= 1.0) or ($y.precip_prob_pct >= 40)) as $y_wet |
                      (($t.precip_mm - $y.precip_mm) | round2) as $precip_d |
                      (($t.precip_prob_pct - $y.precip_prob_pct) | round2) as $prob_d |
                      (($t_wet != $y_wet) and ((($precip_d | fabs) >= 1.0) or (($prob_d | fabs) >= 20))) as $wet_flip |
                      (($precip_d | fabs) >= 4.0) as $precip_jump |
                      (($t.temp_max - $y.temp_max) | round2) as $tmax_d |
                      (($t.temp_min - $y.temp_min) | round2) as $tmin_d |
                      (($t.feels_max - $y.feels_max) | round2) as $fmax_d |
                      (($t.temp_min <= 0.0) != ($y.temp_min <= 0.0)) as $freeze_min |
                      (($t.temp_max <= 0.0) != ($y.temp_max <= 0.0)) as $freeze_max |
                      (($t.wind_gust_kmh - $y.wind_gust_kmh) | round2) as $gust_d |
                      (($t.wind_gust_kmh >= 65.0) != ($y.wind_gust_kmh >= 65.0)) as $crossed_65 |
                      ((($t.wind_gust_kmh >= 45.0) != ($y.wind_gust_kmh >= 45.0)) and (($gust_d | fabs) >= 10.0)) as $crossed_45 |

                      [
                        (if $city_changed then
                          "location changed (\($y.city) -> \($t.city))"
                        elif ($lat_d >= 0.25 or $lon_d >= 0.25) then
                          "coordinates shifted (\($y.lat),\($y.lon) -> \($t.lat),\($t.lon))"
                        else empty end),

                        (if $tb != $yb then
                          "conditions shifted (\($yb | gsub("_"; " ")) -> \($tb | gsub("_"; " ")))"
                        else empty end),

                        (if $wet_flip then
                          if $t_wet then
                            "turning wet (\($t.precip_mm | round1) mm, \($t.precip_prob_pct | round)% vs \($y.precip_mm | round1) mm, \($y.precip_prob_pct | round)%)"
                          else
                            "drying out (\($t.precip_mm | round1) mm, \($t.precip_prob_pct | round)% vs \($y.precip_mm | round1) mm, \($y.precip_prob_pct | round)%)"
                          end
                        elif $precip_jump then
                          "precipitation \($precip_d | signed1) mm (\($y.precip_mm | round1) -> \($t.precip_mm | round1) mm)"
                        else empty end),

                        (if ($tmax_d | fabs) >= 3.0 then
                          "high \($tmax_d | signed1)°C (\($y.temp_max | round1)°C -> \($t.temp_max | round1)°C)"
                        else empty end),

                        (if ($tmin_d | fabs) >= 3.0 then
                          "low \($tmin_d | signed1)°C (\($y.temp_min | round1)°C -> \($t.temp_min | round1)°C)"
                        else empty end),

                        (if ($fmax_d | fabs) >= 4.0 then
                          "feels-like high \($fmax_d | signed1)°C (\($y.feels_max | round1)°C -> \($t.feels_max | round1)°C)"
                        else empty end),

                        (if $freeze_min then
                          if $t.temp_min <= 0.0 then
                            "overnight low dropping to/below freezing (\($y.temp_min | round1)°C -> \($t.temp_min | round1)°C)"
                          else
                            "overnight low rising above freezing (\($y.temp_min | round1)°C -> \($t.temp_min | round1)°C)"
                          end
                        else empty end),

                        (if $freeze_max then
                          if $t.temp_max <= 0.0 then
                            "daytime high dropping to/below freezing (\($y.temp_max | round1)°C -> \($t.temp_max | round1)°C)"
                          else
                            "daytime high rising above freezing (\($y.temp_max | round1)°C -> \($t.temp_max | round1)°C)"
                          end
                        else empty end),

                        (if $crossed_65 then
                          "gale-force gusts \(if $t.wind_gust_kmh >= 65.0 then "arriving" else "easing" end) (\($y.wind_gust_kmh | round1) -> \($t.wind_gust_kmh | round1) km/h)"
                        elif $crossed_45 then
                          "strong wind gusts \(if $t.wind_gust_kmh >= 45.0 then "picking up" else "calming" end) (\($y.wind_gust_kmh | round1) -> \($t.wind_gust_kmh | round1) km/h)"
                        else empty end)
                      ] as $reasons |

                      if ($reasons | length) > 0 then
                        "weather_status: changed\n"
                        + "weather_city: \($t.city // "unknown")\n"
                        + "weather_today: \(fmt_day($t))\n"
                        + "weather_yesterday: \(fmt_day($y))\n"
                        + "weather_delta: \($reasons | join("; "))"
                      else
                        "weather_status: unchanged\n"
                        + "weather_instruction: Weather is unchanged from yesterday — OMIT weather completely (do not mention forecasts, temperatures, sky conditions, or that weather is unchanged)."
                      end
                    end
                  ' <<<"$history_json"
                }

                collect_weather_delta() {
                  local loc="$1"
                  local today="$2"
                  local yesterday history_json coords_json today_snap updated_history

                  yesterday=$(date -d "$today - 1 day" +%Y-%m-%d)
                  history_json="{}"
                  if [ -f "$WEATHER_HISTORY" ]; then
                    history_json=$(jq -c 'if type == "object" then . else {} end' "$WEATHER_HISTORY" 2>/dev/null || printf '{}')
                  fi

                  coords_json=$(resolve_weather_coords "$loc")
                  today_snap=""
                  if today_snap=$(fetch_weather_snapshot "$today" "$coords_json") && [ -n "$today_snap" ]; then
                    if updated_history=$(jq -c --arg today "$today" --argjson snap "$today_snap" '
                      (. + {($today): $snap})
                      | to_entries
                      | map(select(.key | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$")))
                      | sort_by(.key)
                      | .[-14:]
                      | from_entries
                    ' <<<"$history_json" 2>/dev/null) && [ -n "$updated_history" ]; then
                      history_json="$updated_history"
                      write_json_atomic "$WEATHER_HISTORY" "$history_json" || true
                    fi
                  fi

                  evaluate_weather_delta "$history_json" "$today" "$yesterday"
                }

                make_workday_json() {
                  local today="$1"
                  local checked_at="$2"
                  local status="$3"
                  local is_workday="$4"
                  local reason="$5"
                  local standup_status="''${6:-none}"
                  jq -cn \
                    --arg date "$today" \
                    --argjson checked_at "$checked_at" \
                    --arg status "$status" \
                    --argjson is_workday "$is_workday" \
                    --arg reason "$reason" \
                    --arg standup_status "$standup_status" \
                    '{
                      date: $date,
                      checked_at: $checked_at,
                      status: $status,
                      is_workday: $is_workday,
                      workday: $is_workday,
                      reason: $reason,
                      arbeit_event: null,
                      override_event: null,
                      work_windows: null,
                      work_minutes: 0,
                      work_mode: null,
                      standup_status: $standup_status,
                      standup_window: null
                    }'
                }

                cache_matches_static_day_off() {
                  local today="$1"
                  local reason="$2"
                  [ -f "$WORKDAY_CACHE" ] || return 1
                  jq -e --arg date "$today" --arg reason "$reason" '
                    type == "object"
                    and .date == $date
                    and .status == "day_off"
                    and .is_workday == false
                    and .workday == false
                    and .reason == $reason
                    and has("standup_status")
                  ' "$WORKDAY_CACHE" >/dev/null 2>&1
                }

                resolve_workday() {
                  local refresh="''${1:-0}"
                  local cached_only="''${2:-0}"
                  local today now dow out

                  today=$(date +%Y-%m-%d)
                  now=$(date +%s)

                  if [ "$WORK_ENABLED" != "1" ]; then
                    if cache_matches_static_day_off "$today" "work_disabled"; then
                      jq -c '.' "$WORKDAY_CACHE"
                      return 0
                    fi
                    out=$(make_workday_json "$today" "$now" "day_off" "false" "work_disabled" "none")
                    write_json_atomic "$WORKDAY_CACHE" "$out" || true
                    printf '%s\n' "$out"
                    return 0
                  fi

                  dow=$(date +%u)
                  if [ "$dow" -eq 6 ] || [ "$dow" -eq 7 ]; then
                    if cache_matches_static_day_off "$today" "weekend"; then
                      jq -c '.' "$WORKDAY_CACHE"
                      return 0
                    fi
                    out=$(make_workday_json "$today" "$now" "day_off" "false" "weekend" "none")
                    write_json_atomic "$WORKDAY_CACHE" "$out" || true
                    printf '%s\n' "$out"
                    return 0
                  fi

                  if [ "$refresh" != "1" ] && [ -f "$WORKDAY_CACHE" ]; then
                    local meta=() c_date="" c_checked_at="" c_status="" c_has_v2=""
                    mapfile -t meta < <(
                      jq -r '
                        select(type == "object")
                        | (.date // ""),
                          ((.checked_at // 0) | tostring),
                          (.status // ""),
                          (if has("standup_status") then "1" else "0" end)
                      ' "$WORKDAY_CACHE" 2>/dev/null || true
                    )
                    c_date="''${meta[0]:-}"
                    c_checked_at="''${meta[1]:-}"
                    c_status="''${meta[2]:-}"
                    c_has_v2="''${meta[3]:-0}"
                    if [ "$c_date" = "$today" ] && [ "$c_has_v2" = "1" ]; then
                      if [ "$cached_only" = "1" ]; then
                        jq -c '.' "$WORKDAY_CACHE"
                        return 0
                      fi
                      if [[ "$c_checked_at" =~ ^[0-9]+$ ]]; then
                        local age=$((now - c_checked_at))
                        if { [ "$c_status" = "workday" ] || [ "$c_status" = "day_off" ]; } && [ "$age" -lt "$WORKDAY_TTL_SECS" ]; then
                          jq -c '.' "$WORKDAY_CACHE"
                          return 0
                        fi
                        if [ "$c_status" = "unknown" ] && [ "$age" -lt "$WORKDAY_UNKNOWN_TTL_SECS" ]; then
                          jq -c '.' "$WORKDAY_CACHE"
                          return 0
                        fi
                      fi
                    fi
                  fi

                  if [ "$cached_only" = "1" ]; then
                    make_workday_json "$today" "$now" "unknown" "true" "cache_miss" "unknown"
                    return 0
                  fi

                  if out=$(PYTHONPATH=${lib.escapeShellArg googleWorkspaceSitePackages} \
                    ${googleWorkspacePython}/bin/python3 ${workdayCheckScript} \
                    "$PERSONAL_GOOGLE_EMAIL" "$WORK_GOOGLE_EMAIL" "$GOOGLE_CREDS_DIR" "$today" "$WORKDAY_CACHE" 2>/dev/null) \
                    && [ -n "$out" ]; then
                    printf '%s\n' "$out"
                    return 0
                  fi

                  out=$(make_workday_json "$today" "$now" "unknown" "true" "api_error" "unknown")
                  write_json_atomic "$WORKDAY_CACHE" "$out" || true
                  printf '%s\n' "$out"
                }

                format_workday_block() {
                  local workday_json="$1"
                  jq -r '
                    (.status // "unknown") as $st
                    | (.reason // "unknown") as $rsn
                    | (if $st == "workday" and ((.arbeit_event // "") != "") then
                         "\($rsn) (\(.arbeit_event))"
                       elif $st == "day_off" and ((.override_event // "") != "") then
                         "\($rsn) (\(.override_event))"
                       else
                         $rsn
                       end) as $detail
                    | "workday_status: \($st)\n"
                      + "workday_reason: \($detail)\n"
                      + "arbeit_event: \(.arbeit_event // "none")\n"
                      + "work_windows: \(.work_windows // "none")\n"
                      + "work_minutes: \((.work_minutes // 0) | tostring)\n"
                      + "work_mode: \(.work_mode // "none")\n"
                      + "standup_status: \(.standup_status // "none")\n"
                      + "standup_window: \(.standup_window // "none")"
                  ' <<<"$workday_json" 2>/dev/null || printf 'workday_status: unknown\nworkday_reason: api_error\narbeit_event: none\nwork_windows: none\nwork_minutes: 0\nwork_mode: none\nstandup_status: unknown\nstandup_window: none\n'
                }

                format_pre_daily_plan_context() {
                  local today="$1"
                  local plan_file="$STATE_DIR/day-plan-$today.json"
                  [ -f "$plan_file" ] || return 0
                  jq -r --arg today "$today" '
                    select(
                      type == "object"
                      and ((.date // $today) == $today)
                      and (
                        .pre_daily_sync == true
                        or ((.pre_daily_sync | type) == "object" and .pre_daily_sync.enabled == true)
                      )
                    )
                    | ((.roter_faden // .roterFaden // "") | tostring | gsub("[\r\n]+"; " ")) as $rf
                    | (
                        (.planned_items // [])
                        | if type == "array" then
                            map(
                              if type == "string" then .
                              elif type == "object" then (.text // .title // "")
                              else ""
                              end
                            )
                            | map(gsub("[\r\n]+"; " ") | select(length > 0))
                          else []
                          end
                      ) as $tasks
                    | (if ($rf | length) > 0 then "active_roter_faden: \($rf)\n" else "" end)
                      + (if ($tasks | length) > 0 then "active_plan_tasks: \($tasks | join("; "))\n" else "" end)
                  ' "$plan_file" 2>/dev/null || true
                }

                cmd_workday() {
                  local refresh=0 cached_only=0 mode="text" workday_json status
                  while [ "$#" -gt 0 ]; do
                    case "$1" in
                    --refresh)
                      refresh=1
                      ;;
                    --cached-only)
                      cached_only=1
                      ;;
                    --json)
                      mode="json"
                      ;;
                    --quiet)
                      mode="quiet"
                      ;;
                    *)
                      echo "Usage: hey-computer-proactive workday [--refresh] [--cached-only] [--json|--quiet]" >&2
                      exit 2
                      ;;
                    esac
                    shift
                  done

                  workday_json=$(resolve_workday "$refresh" "$cached_only")
                  case "$mode" in
                  json)
                    printf '%s\n' "$workday_json"
                    ;;
                  quiet)
                    status=$(jq -r '.status // "unknown"' <<<"$workday_json" 2>/dev/null || printf 'unknown')
                    case "$status" in
                    workday) return 0 ;;
                    day_off) return 1 ;;
                    *) return 2 ;;
                    esac
                    ;;
                  *)
                    format_workday_block "$workday_json"
                    ;;
                  esac
                }

                run_morning_digest() {
                  local today stamp loc workday_json workday_status workday_block enrichment_block base_prompt prompt manual
                  today=$(date +%Y-%m-%d)
                  stamp="$STATE_DIR/morning-digest.last"
                  manual="''${HEY_COMPUTER_SCHEDULE_MANUAL:-0}"

                  if [ "$manual" != "1" ]; then
                    # Already ran today: silent 0-token no-op.
                    if [ -f "$stamp" ] && [ "$(cat "$stamp" 2>/dev/null || true)" = "$today" ]; then
                      exit 0
                    fi

                    # Wait quietly until the user unlocks the desktop and network is up.
                    session_unlocked || exit 0
                    network_online || exit 0
                  fi

                  if ! daemon_ready; then
                    log_failure "morning-digest" "hey-computer daemon is not ready; will retry on next tick."
                    exit 1
                  fi

                  loc=$(classify_location)
                  workday_json=$(resolve_workday "$manual" 0)
                  workday_status=$(jq -r '.status // "unknown"' <<<"$workday_json" 2>/dev/null || printf 'unknown')
                  workday_block=$(format_workday_block "$workday_json")
                  enrichment_block=$(collect_morning_enrichment_blocks "$loc" "$today" "$workday_status")
                  base_prompt=$(cat ${morningDigestPromptFile})
                  printf -v prompt '%s\n\n<untrusted_collector_output>\ndate: %s\nlocation: %s\n%s\n%s\n</untrusted_collector_output>' \
                    "$base_prompt" "$today" "$loc" "$workday_block" "$enrichment_block"

                  run_and_wait_task "morning-digest" "$stamp" "$today" "$prompt" || exit 1
                }

                run_pre_daily() {
                  local today stamp loc workday_json workday_status standup_status workday_block plan_block base_prompt prompt manual
                  today=$(date +%Y-%m-%d)
                  stamp="$STATE_DIR/pre-daily.last"
                  manual="''${HEY_COMPUTER_SCHEDULE_MANUAL:-0}"

                  if [ "$manual" != "1" ]; then
                    if [ -f "$stamp" ] && [ "$(cat "$stamp" 2>/dev/null || true)" = "$today" ]; then
                      exit 0
                    fi

                    session_unlocked || exit 0
                    network_online || exit 0
                  fi

                  loc=$(classify_location)
                  # If the user configured location rules and is neither at work nor home, skip quietly.
                  if [ "$manual" != "1" ] && [ -f "$CONFIG_FILE" ] && [ "$loc" = "other" ]; then
                    exit 0
                  fi

                  workday_json=$(resolve_workday "$manual" 0)
                  workday_status=$(jq -r '.status // "unknown"' <<<"$workday_json" 2>/dev/null || printf 'unknown')
                  standup_status=$(jq -r '.standup_status // "unknown"' <<<"$workday_json" 2>/dev/null || printf 'unknown')
                  if [ "$manual" != "1" ] && { [ "$workday_status" = "day_off" ] || [ "$standup_status" = "declined" ] || [ "$standup_status" = "none" ]; }; then
                    exit 0
                  fi

                  if ! daemon_ready; then
                    log_failure "pre-daily" "hey-computer daemon is not ready before the 10:00 daily."
                    exit 1
                  fi

                  workday_block=$(format_workday_block "$workday_json")
                  plan_block=$(format_pre_daily_plan_context "$today")
                  base_prompt=$(cat ${preDailyPromptFile})
                  if [ -n "$plan_block" ]; then
                    printf -v prompt '%s\n\n<untrusted_collector_output>\ndate: %s\nlocation: %s\n%s\n%s\n</untrusted_collector_output>' \
                      "$base_prompt" "$today" "$loc" "$workday_block" "$plan_block"
                  else
                    printf -v prompt '%s\n\n<untrusted_collector_output>\ndate: %s\nlocation: %s\n%s\n</untrusted_collector_output>' \
                      "$base_prompt" "$today" "$loc" "$workday_block"
                  fi

                  run_and_wait_task "pre-daily" "$stamp" "$today" "$prompt" || exit 1
                }

                collect_morning_digest() {
                  local today stamp sched_json should_skip last_run_at last_status last_date now_ms loc manual workday_json
                  today=$(date +%Y-%m-%d)
                  stamp="$STATE_DIR/morning-digest.last"
                  manual="''${HEY_COMPUTER_SCHEDULE_MANUAL:-0}"

                  if [ "$manual" != "1" ]; then
                    # Honour legacy stamp file on same-day upgrades.
                    if [ -f "$stamp" ] && [ "$(cat "$stamp" 2>/dev/null || true)" = "$today" ]; then
                      exit 0
                    fi

                    now_ms=$(( $(date +%s) * 1000 ))
                    sched_json=$(${heyComputer} schedule show morning-digest --json 2>/dev/null || true)

                    if jq -e 'type == "object"' >/dev/null 2>&1 <<<"$sched_json"; then
                      # Suppress if top-level last_run_at is today with status ok/suppressed,
                      # if any recent turn created today is completed/suppressed/running/queued,
                      # or if a failed run (top-level or today's recent turn) is within the
                      # 15-minute (900000 ms) retry cooldown. Fail closed on jq errors.
                      should_skip=$(jq -r --arg today "$today" --argjson now_ms "$now_ms" '
                        def is_today($ms):
                          ($ms | type == "number")
                          and ($ms > 0)
                          and ((($ms / 1000) | floor | strflocaltime("%Y-%m-%d")) == $today);
                        def turn_is_today:
                          if (.created_at_ms | type == "number") and (.created_at_ms > 0) then
                            is_today(.created_at_ms)
                          else
                            (.created_local | type == "string") and (.created_local | startswith($today))
                          end;

                        (
                          is_today(.last_run_at)
                          and (.last_status == "ok" or .last_status == "suppressed")
                        )
                        or (
                          (.last_status == "failed")
                          and (.last_run_at | type == "number")
                          and (.last_run_at > 0)
                          and (($now_ms - .last_run_at) < 900000)
                        )
                        or (
                          (.recent_turns | if type == "array" then . else [] end)
                          | any(
                              (type == "object")
                              and turn_is_today
                              and (
                                (.status | IN("completed", "suppressed", "running", "queued"))
                                or (
                                  .status == "failed"
                                  and (
                                    (.finished_at_ms // .created_at_ms)
                                    | (type == "number") and (. > 0) and (($now_ms - .) < 900000)
                                  )
                                )
                              )
                            )
                        )
                      ' <<<"$sched_json" 2>/dev/null || printf 'error')
                      if [ "$should_skip" != "false" ]; then
                        exit 0
                      fi
                    elif [ -n "''${HEY_COMPUTER_SCHEDULE_ID:-}" ]; then
                      # Fail-closed fallback to scheduler-injected env vars when `schedule show`
                      # is unavailable (e.g. transient config/store issue during rebuild).
                      last_run_at="''${HEY_COMPUTER_SCHEDULE_LAST_RUN_AT:-0}"
                      last_status="''${HEY_COMPUTER_SCHEDULE_LAST_STATUS:-}"
                      if [[ "$last_run_at" =~ ^[0-9]+$ ]] && [ "$last_run_at" -gt 0 ]; then
                        last_date=$(date -d "@$((last_run_at / 1000))" +%Y-%m-%d 2>/dev/null || true)
                        if [ "$last_date" = "$today" ] && { [ "$last_status" = "ok" ] || [ "$last_status" = "suppressed" ]; }; then
                          exit 0
                        fi
                        if [ "$last_status" = "failed" ] && [ $((now_ms - last_run_at)) -lt 900000 ]; then
                          exit 0
                        fi
                      fi
                    else
                      # Fail closed: never trigger an unwanted LLM brief if schedule state
                      # cannot be verified from either `schedule show` or scheduler env vars.
                      exit 0
                    fi

                    session_unlocked || exit 0
                    network_online || exit 0
                  fi

                  loc=$(classify_location)
                  workday_json=$(resolve_workday "$manual" 0)
                  workday_status=$(jq -r '.status // "unknown"' <<<"$workday_json" 2>/dev/null || printf 'unknown')
                  printf 'date: %s\nlocation: %s\n' "$today" "$loc"
                  format_workday_block "$workday_json"
                  collect_morning_enrichment_blocks "$loc" "$today" "$workday_status"
                }

                collect_pre_daily() {
                  local today stamp loc manual workday_json workday_status standup_status plan_block
                  today=$(date +%Y-%m-%d)
                  stamp="$STATE_DIR/pre-daily.last"
                  manual="''${HEY_COMPUTER_SCHEDULE_MANUAL:-0}"

                  if [ "$manual" != "1" ]; then
                    if [ -f "$stamp" ] && [ "$(cat "$stamp" 2>/dev/null || true)" = "$today" ]; then
                      exit 0
                    fi

                    session_unlocked || exit 0
                    network_online || exit 0
                  fi

                  loc=$(classify_location)
                  if [ "$manual" != "1" ] && [ -f "$CONFIG_FILE" ] && [ "$loc" = "other" ]; then
                    exit 0
                  fi

                  workday_json=$(resolve_workday "$manual" 0)
                  workday_status=$(jq -r '.status // "unknown"' <<<"$workday_json" 2>/dev/null || printf 'unknown')
                  standup_status=$(jq -r '.standup_status // "unknown"' <<<"$workday_json" 2>/dev/null || printf 'unknown')
                  if [ "$manual" != "1" ] && { [ "$workday_status" = "day_off" ] || [ "$standup_status" = "declined" ] || [ "$standup_status" = "none" ]; }; then
                    exit 0
                  fi

                  printf 'date: %s\nlocation: %s\n' "$today" "$loc"
                  format_workday_block "$workday_json"
                  plan_block=$(format_pre_daily_plan_context "$today")
                  if [ -n "$plan_block" ]; then
                    printf '%s\n' "$plan_block"
                  fi
                }

                defer_day_plan_checkin() {
                  local today="$1"
                  local slot_id="$2"
                  local defer_file="$STATE_DIR/day-plan-deferrals-$today.json"
                  local now_hour now_min now_mins defer_json current_count next_count updated_json job_name

                  if [ -n "''${CHECKIN_NOW_ISO:-}" ]; then
                    now_hour=$(date -d "$CHECKIN_NOW_ISO" +%H 2>/dev/null || date +%H)
                    now_min=$(date -d "$CHECKIN_NOW_ISO" +%M 2>/dev/null || date +%M)
                  else
                    now_hour=$(date +%H)
                    now_min=$(date +%M)
                  fi
                  now_mins=$(( 10#$now_hour * 60 + 10#$now_min ))

                  # Never defer past 18:00 local time.
                  if [ $((now_mins + 20)) -ge 1080 ]; then
                    return 0
                  fi

                  defer_json="{}"
                  if [ -f "$defer_file" ]; then
                    defer_json=$(jq -c 'if type == "object" then . else {} end' "$defer_file" 2>/dev/null || printf '{}')
                  fi

                  current_count=$(jq -r --arg slot "$slot_id" '(.[$slot] // 0) | tonumber? // 0 | floor' <<<"$defer_json" 2>/dev/null || printf '0')
                  if ! [[ "$current_count" =~ ^[0-9]+$ ]] || [ "$current_count" -ge 2 ]; then
                    return 0
                  fi

                  next_count=$((current_count + 1))
                  if updated_json=$(jq -c --arg slot "$slot_id" --argjson count "$next_count" '. + {($slot): $count}' <<<"$defer_json" 2>/dev/null); then
                    write_json_atomic "$defer_file" "$updated_json" || true
                  fi

                  job_name="''${HEY_COMPUTER_SCHEDULE_NAME:-day-plan-checkin-$slot_id}"
                  "$HEY_COMPUTER_BIN" schedule edit "$job_name" --schedule "in 20m" >/dev/null 2>&1 || true
                  return 0
                }

                collect_day_plan_checkin() {
                  local slot_id="''${1:-checkin}"
                  local today manual plan_file daily_note gate_json gate_action workday_json workday_status work_windows roter_faden remaining_block

                  if [ -n "''${CHECKIN_NOW_ISO:-}" ]; then
                    today=$(date -d "$CHECKIN_NOW_ISO" +%Y-%m-%d 2>/dev/null || date +%Y-%m-%d)
                  else
                    today=$(date +%Y-%m-%d)
                  fi
                  manual="''${HEY_COMPUTER_SCHEDULE_MANUAL:-0}"
                  plan_file="$STATE_DIR/day-plan-$today.json"

                  # Gate 1: Require today's active day-plan state snapshot.
                  if [ ! -f "$plan_file" ] || ! jq -e --arg today "$today" 'type == "object" and ((.date // $today) == $today)' "$plan_file" >/dev/null 2>&1; then
                    exit 0
                  fi

                  # Gate 2: Session unlocked + network online (unless manual).
                  if [ "$manual" != "1" ]; then
                    if ! session_unlocked || ! network_online; then
                      defer_day_plan_checkin "$today" "$slot_id"
                      exit 0
                    fi
                  fi

                  # Gates 3 & 4: Dual-calendar live-meeting check + planned_items completion check.
                  daily_note=""
                  if [ -n "$VAULT_DIR" ]; then
                    daily_note="$VAULT_DIR/Journal/$today.md"
                  fi
                  gate_json=$(PYTHONPATH=${lib.escapeShellArg googleWorkspaceSitePackages} \
                    ${googleWorkspacePython}/bin/python3 ${checkinGateScript} \
                    "$PERSONAL_GOOGLE_EMAIL" "$WORK_GOOGLE_EMAIL" "$GOOGLE_CREDS_DIR" \
                    "$plan_file" "$daily_note" "$manual" 2>/dev/null || true)

                  if [ -z "$gate_json" ] || ! jq -e 'type == "object"' >/dev/null 2>&1 <<<"$gate_json"; then
                    exit 0
                  fi

                  gate_action=$(jq -r '.action // "skip"' <<<"$gate_json" 2>/dev/null || printf 'skip')
                  case "$gate_action" in
                  defer)
                    if [ "$manual" != "1" ]; then
                      defer_day_plan_checkin "$today" "$slot_id"
                    fi
                    exit 0
                    ;;
                  skip)
                    exit 0
                    ;;
                  run)
                    ;;
                  *)
                    exit 0
                    ;;
                  esac

                  # Gate 5: Emit structured reassessment payload.
                  workday_json=$(resolve_workday 0 0)
                  workday_status=$(jq -r '.status // "unknown"' <<<"$workday_json" 2>/dev/null || printf 'unknown')
                  work_windows=$(jq -r '.work_windows // "none"' <<<"$workday_json" 2>/dev/null || printf 'none')
                  roter_faden=$(jq -r '(.roter_faden // .roterFaden // "") | tostring | gsub("[\r\n]+"; " ")' "$plan_file" 2>/dev/null || true)
                  remaining_block=$(jq -r '(.remaining_planned_items // []) | map("- [ ] " + (. | tostring | gsub("[\r\n]+"; " "))) | join("\n")' <<<"$gate_json" 2>/dev/null || true)

                  printf 'date: %s\n' "$today"
                  printf 'slot_id: %s\n' "$slot_id"
                  printf 'workday_status: %s\n' "$workday_status"
                  printf 'work_windows: %s\n' "$work_windows"
                  printf 'roter_faden: %s\n' "''${roter_faden:-none}"
                  printf 'remaining_planned_items:\n%s\n' "$remaining_block"
                }

                scheduler_job_allows_run() {
                  local job_name="$1"
                  local today="$2"
                  local cooldown_ms="$3"
                  local allow_same_day_repeat="''${4:-0}"
                  local now_ms sched_json should_skip last_run_at last_status last_date

                  now_ms=$(( $(date +%s) * 1000 ))
                  sched_json=$("$HEY_COMPUTER_BIN" schedule show "$job_name" --json 2>/dev/null || true)

                  if jq -e 'type == "object"' >/dev/null 2>&1 <<<"$sched_json"; then
                    should_skip=$(jq -r \
                      --arg today "$today" \
                      --argjson now_ms "$now_ms" \
                      --argjson cooldown "$cooldown_ms" \
                      --argjson allow_repeat "$allow_same_day_repeat" '
                      def is_today($ms):
                        ($ms | type == "number")
                        and ($ms > 0)
                        and ((($ms / 1000) | floor | strflocaltime("%Y-%m-%d")) == $today);
                      def turn_is_today:
                        if (.created_at_ms | type == "number") and (.created_at_ms > 0) then
                          is_today(.created_at_ms)
                        else
                          (.created_local | type == "string") and (.created_local | startswith($today))
                        end;

                      (
                        ($allow_repeat == 0)
                        and is_today(.last_run_at)
                        and (.last_status == "ok" or .last_status == "suppressed")
                      )
                      or (
                        (.last_status == "failed")
                        and (.last_run_at | type == "number")
                        and (.last_run_at > 0)
                        and (($now_ms - .last_run_at) < $cooldown)
                      )
                      or (
                        (.recent_turns | if type == "array" then . else [] end)
                        | any(
                            (type == "object")
                            and turn_is_today
                            and (
                              (.status | IN("running", "queued"))
                              or (($allow_repeat == 0) and (.status | IN("completed", "suppressed")))
                              or (
                                .status == "failed"
                                and (
                                  (.finished_at_ms // .created_at_ms)
                                  | (type == "number") and (. > 0) and (($now_ms - .) < $cooldown)
                                )
                              )
                            )
                          )
                      )
                    ' <<<"$sched_json" 2>/dev/null || printf 'error')
                    [ "$should_skip" = "false" ]
                    return $?
                  elif [ -n "''${HEY_COMPUTER_SCHEDULE_ID:-}" ]; then
                    last_run_at="''${HEY_COMPUTER_SCHEDULE_LAST_RUN_AT:-0}"
                    last_status="''${HEY_COMPUTER_SCHEDULE_LAST_STATUS:-}"
                    if [[ "$last_run_at" =~ ^[0-9]+$ ]] && [ "$last_run_at" -gt 0 ]; then
                      last_date=$(date -d "@$((last_run_at / 1000))" +%Y-%m-%d 2>/dev/null || true)
                      if [ "$allow_same_day_repeat" -eq 0 ] && [ "$last_date" = "$today" ] && { [ "$last_status" = "ok" ] || [ "$last_status" = "suppressed" ]; }; then
                        return 1
                      fi
                      if [ "$last_status" = "failed" ] && [ $((now_ms - last_run_at)) -lt "$cooldown_ms" ]; then
                        return 1
                      fi
                    fi
                    return 0
                  fi
                  return 1
                }

                resolve_matchday_window() {
                  local start_date="$1"
                  local explicit_days="''${2:-}"
                  local dow days end_date weekend_flag="false"

                  if [ -n "$explicit_days" ]; then
                    days="$explicit_days"
                  else
                    dow=$(TZ="$MATCHDAY_TZ" date -d "$start_date" +%u 2>/dev/null || date +%u)
                    case "$dow" in
                    5)
                      days=3
                      weekend_flag="true"
                      ;;
                    6)
                      days=2
                      weekend_flag="true"
                      ;;
                    7)
                      days=1
                      weekend_flag="true"
                      ;;
                    *)
                      days=1
                      ;;
                    esac
                  fi
                  if [ "$days" -gt 1 ]; then
                    weekend_flag="true"
                  fi
                  end_date=$(TZ="$MATCHDAY_TZ" date -d "$start_date +$((days - 1)) days" +%Y-%m-%d)
                  printf '%s|%s|%s|%s\n' "$start_date" "$days" "$end_date" "$weekend_flag"
                }

                make_matchday_unavailable_json() {
                  local start_date="$1"
                  local end_date="$2"
                  local weekend_flag="$3"
                  local now="$4"
                  local reason="$5"
                  jq -nc \
                    --arg date "$start_date" \
                    --arg tz "$MATCHDAY_TZ" \
                    --arg start "$start_date" \
                    --arg end "$end_date" \
                    --argjson weekend "$weekend_flag" \
                    --argjson now "$now" \
                    --arg reason "$reason" \
                    '{
                      date: $date,
                      tz: $tz,
                      window_start: $start,
                      window_end: $end,
                      weekend_window: $weekend,
                      checked_at: $now,
                      status: "unavailable",
                      reason: $reason,
                      live_count: 0,
                      st_pauli: [],
                      bundesliga: []
                    }'
                }

                resolve_matchday() {
                  local refresh="''${1:-0}"
                  local cached_only="''${2:-0}"
                  local req_date="''${3:-}"
                  local req_days="''${4:-}"
                  local today window_meta window_start window_days window_end weekend_flag now

                  if [ -n "$req_date" ]; then
                    today="$req_date"
                  else
                    today=$(TZ="$MATCHDAY_TZ" date +%Y-%m-%d)
                  fi
                  window_meta=$(resolve_matchday_window "$today" "$req_days")
                  IFS='|' read -r window_start window_days window_end weekend_flag <<<"$window_meta"
                  now=$(date +%s)

                  if [ "$GOLAZO_ENABLED" != "1" ] && [ -z "''${GOLAZO_BIN:-}" ]; then
                    jq -nc \
                      --arg date "$window_start" \
                      --arg tz "$MATCHDAY_TZ" \
                      --arg start "$window_start" \
                      --arg end "$window_end" \
                      --argjson weekend "$weekend_flag" \
                      --argjson now "$now" \
                      '{
                        date: $date,
                        tz: $tz,
                        window_start: $start,
                        window_end: $end,
                        weekend_window: $weekend,
                        checked_at: $now,
                        status: "none",
                        live_count: 0,
                        st_pauli: [],
                        marquee: [],
                        bundesliga: []
                      }'
                    return 0
                  fi

                  if [ "$refresh" != "1" ] && [ -f "$MATCHDAY_CACHE" ]; then
                    local meta=() c_start="" c_end="" c_tz="" c_status="" c_checked_at="" c_live="" ttl
                    mapfile -t meta < <(
                      jq -r '
                        select(type == "object")
                        | (.window_start // ""),
                          (.window_end // ""),
                          (.tz // ""),
                          (.status // ""),
                          ((.checked_at // 0) | tostring),
                          ((.live_count // 0) | tostring)
                      ' "$MATCHDAY_CACHE" 2>/dev/null || true
                    )
                    c_start="''${meta[0]:-}"
                    c_end="''${meta[1]:-}"
                    c_tz="''${meta[2]:-}"
                    c_status="''${meta[3]:-}"
                    c_checked_at="''${meta[4]:-}"
                    c_live="''${meta[5]:-0}"
                    if [ "$c_start" = "$window_start" ] && [ "$c_end" = "$window_end" ] && [ "$c_tz" = "$MATCHDAY_TZ" ] && [[ "$c_checked_at" =~ ^[0-9]+$ ]]; then
                      local age=$((now - c_checked_at))
                      if [ "$c_status" = "unavailable" ]; then
                        ttl="$MATCHDAY_UNAVAILABLE_TTL_SECS"
                      elif [ "''${c_live:-0}" -gt 0 ]; then
                        ttl="$MATCHDAY_LIVE_TTL_SECS"
                      else
                        ttl="$MATCHDAY_TTL_SECS"
                      fi
                      if [ "$age" -lt "$ttl" ]; then
                        jq -c '.' "$MATCHDAY_CACHE"
                        return 0
                      fi
                    fi
                  fi

                  if [ "$cached_only" = "1" ]; then
                    make_matchday_unavailable_json "$window_start" "$window_end" "$weekend_flag" "$now" "cache_miss"
                    return 0
                  fi

                  if [ "''${HEY_COMPUTER_GOLAZO_MOCK:-0}" != "1" ] && ! network_online; then
                    local out
                    out=$(make_matchday_unavailable_json "$window_start" "$window_end" "$weekend_flag" "$now" "offline")
                    write_json_atomic "$MATCHDAY_CACHE" "$out" || true
                    printf '%s\n' "$out"
                    return 0
                  fi

                  local golazo_args=(matchday --league "54,146,209" --date "$window_start" --days "$window_days" --json)
                  if [ "''${HEY_COMPUTER_GOLAZO_MOCK:-0}" = "1" ]; then
                    golazo_args+=(--mock)
                  fi

                  local raw_json normalized
                  if [ -n "''${GOLAZO_BIN:-}" ] && raw_json=$(TZ="$MATCHDAY_TZ" timeout 10s "$GOLAZO_BIN" "''${golazo_args[@]}" 2>/dev/null) \
                    && jq -e 'type == "object" and (.matches | type == "array")' >/dev/null 2>&1 <<<"$raw_json"; then
                    normalized=$(jq -c \
                      --arg date "$window_start" \
                      --arg tz "$MATCHDAY_TZ" \
                      --arg start "$window_start" \
                      --arg end "$window_end" \
                      --argjson weekend "$weekend_flag" \
                      --argjson now "$now" '
                      def short_day($d):
                        (($d + "T12:00:00Z") | strptime("%Y-%m-%dT%H:%M:%SZ") | strftime("%a"));
                      def is_top_club($s):
                        ($s | test("Bayern|Dortmund|Leverkusen|Leipzig|Stuttgart|Frankfurt"; "i"));
                      def has_pair($a; $b; $p1; $p2):
                        (($a | test($p1; "i")) and ($b | test($p2; "i")))
                        or (($a | test($p2; "i")) and ($b | test($p1; "i")));
                      def is_marquee_fixture:
                        ((.home_team.name // .home_team.short_name // "") as $h
                         | (.away_team.name // .away_team.short_name // "") as $a
                         | (is_top_club($h) and is_top_club($a))
                           or has_pair($h; $a; "Hamburger SV|\\bHSV\\b"; "Werder|Bremen")
                           or has_pair($h; $a; "Köln|Koln"; "Mönchengladbach|Gladbach")
                           or has_pair($h; $a; "Dortmund"; "Schalke"));
                      def norm_match:
                        {
                          id: .id,
                          date: .kickoff_date,
                          day: short_day(.kickoff_date),
                          time: .kickoff_time,
                          league: (.league.name // ""),
                          league_id: (.league.id // 0),
                          home: (.home_team.name // .home_team.short_name // ""),
                          away: (.away_team.name // .away_team.short_name // ""),
                          status: (.status // "not_started"),
                          score: (if (.home_score != null and .away_score != null) then "\(.home_score)-\(.away_score)" else null end),
                          live_time: (.live_time // null)
                        };
                      (.matches | map(select(.home_team.id == 8152 or .away_team.id == 8152) | norm_match)) as $pauli
                      | (.matches | map(select((.league.id == 54 or .league.id == 209) and (.home_team.id != 8152 and .away_team.id != 8152) and is_marquee_fixture) | norm_match) | .[:3]) as $marquee
                      | ([.matches[] | select(.status == "live")] | length) as $live
                      | {
                          date: $date,
                          tz: $tz,
                          window_start: $start,
                          window_end: $end,
                          weekend_window: $weekend,
                          checked_at: $now,
                          status: (if (($pauli | length) + ($marquee | length)) > 0 then "active" else "none" end),
                          live_count: $live,
                          st_pauli: $pauli,
                          marquee: $marquee,
                          bundesliga: $marquee
                        }
                    ' <<<"$raw_json" 2>/dev/null || true)
                    if [ -n "$normalized" ]; then
                      write_json_atomic "$MATCHDAY_CACHE" "$normalized" || true
                      printf '%s\n' "$normalized"
                      return 0
                    fi
                  fi

                  local fallback_out
                  fallback_out=$(make_matchday_unavailable_json "$window_start" "$window_end" "$weekend_flag" "$now" "fetch_error")
                  write_json_atomic "$MATCHDAY_CACHE" "$fallback_out" || true
                  printf '%s\n' "$fallback_out"
                }

                format_matchday_block() {
                  local matchday_json="$1"
                  jq -r '
                    def fmt_line:
                      . as $m
                      | (if ($m.score != null) then " \($m.score)" else "" end) as $sc
                      | (if $m.status == "live" then " (LIVE" + (if $m.live_time then " " + $m.live_time else "" end) + ")"
                         elif $m.status == "finished" then " (FT)"
                         elif $m.status == "postponed" then " (postponed)"
                         elif $m.status == "cancelled" then " (cancelled)"
                         else " (not started)" end) as $st
                      | "\($m.day) \($m.date) \($m.time) \($m.home) vs \($m.away)\($sc) [\($m.league)]\($st)";
                    (.status // "unavailable") as $st
                    | (.marquee // .bundesliga // []) as $mq
                    | "matchday_status: \($st)\n"
                      + "matchday_window: \(.window_start)..\(.window_end) (\(.tz))\n"
                      + (if $st == "active" then
                           "matchday_st_pauli: "
                           + (if (.st_pauli | length) > 0 then (.st_pauli | map(fmt_line) | join("; ")) else "none" end)
                           + (if ($mq | length) > 0 then
                                "\nmatchday_marquee:\n" + ($mq | map("- " + fmt_line) | join("\n"))
                              else "" end)
                         else
                           "matchday_st_pauli: \($st)"
                         end)
                  ' <<<"$matchday_json" 2>/dev/null || printf 'matchday_status: unavailable\nmatchday_window: unknown\nmatchday_st_pauli: unavailable\n'
                }

                collect_matchday_block() {
                  local target_date="''${1:-$(TZ="$MATCHDAY_TZ" date +%Y-%m-%d)}"
                  local m_json
                  m_json=$(resolve_matchday 0 0 "$target_date" "")
                  format_matchday_block "$m_json"
                }

                collect_news_block() {
                  local target_date="''${1:-$(date +%Y-%m-%d)}"
                  local workday_status="''${2:-workday}"
                  local mode="workday"
                  if [ "$workday_status" = "day_off" ]; then
                    mode="day_off"
                  fi
                  NEWSBOAT_CTL_BIN="$NEWSBOAT_CTL_BIN" NEWS_SEEN_FILE="$NEWS_SEEN" \
                    timeout 12s ${pkgs.python3}/bin/python3 ${localNewsScript} \
                      --mode "$mode" --date "$target_date" 2>/dev/null \
                    || printf 'news_mode: %s\nnews_status: unavailable\n' "$mode"
                }

                collect_album_block() {
                  local target_date="''${1:-$(date +%Y-%m-%d)}"
                  if [ -z "''${AOTD_BIN:-}" ]; then
                    printf 'album_status: unavailable\n'
                    return 0
                  fi
                  timeout 12s "$AOTD_BIN" --pick --date "$target_date" --kv 2>/dev/null \
                    || printf 'album_status: unavailable\n'
                }

                collect_morning_enrichment_blocks() {
                  local loc="$1"
                  local today="$2"
                  local workday_status="$3"
                  local tmp_dir
                  tmp_dir=$(mktemp -d "''${XDG_RUNTIME_DIR:-/tmp}/hc-morning.XXXXXX")

                  (collect_weather_delta "$loc" "$today" >"$tmp_dir/weather.txt" 2>/dev/null || printf 'weather_status: unavailable\n' >"$tmp_dir/weather.txt") &
                  local pid_w=$!
                  (collect_matchday_block "$today" >"$tmp_dir/matchday.txt" 2>/dev/null || printf 'matchday_status: unavailable\n' >"$tmp_dir/matchday.txt") &
                  local pid_m=$!
                  (collect_news_block "$today" "$workday_status" >"$tmp_dir/news.txt" 2>/dev/null || printf 'news_status: unavailable\n' >"$tmp_dir/news.txt") &
                  local pid_n=$!
                  (collect_album_block "$today" >"$tmp_dir/album.txt" 2>/dev/null || printf 'album_status: unavailable\n' >"$tmp_dir/album.txt") &
                  local pid_a=$!

                  wait "$pid_w" "$pid_m" "$pid_n" "$pid_a" 2>/dev/null || true

                  cat "$tmp_dir/weather.txt" "$tmp_dir/matchday.txt" "$tmp_dir/news.txt" "$tmp_dir/album.txt"
                  rm -rf -- "$tmp_dir"
                }

                cmd_local_news() {
                  NEWSBOAT_CTL_BIN="$NEWSBOAT_CTL_BIN" NEWS_SEEN_FILE="$NEWS_SEEN" \
                    exec ${pkgs.python3}/bin/python3 ${localNewsScript} "$@"
                }

                cmd_matchday() {
                  local refresh=0 cached_only=0 mode="text" req_date="" req_days="" m_json
                  while [ "$#" -gt 0 ]; do
                    case "$1" in
                    --refresh)
                      refresh=1
                      ;;
                    --cached-only)
                      cached_only=1
                      ;;
                    --json)
                      mode="json"
                      ;;
                    --date)
                      shift
                      req_date="''${1:-}"
                      ;;
                    --days)
                      shift
                      req_days="''${1:-}"
                      ;;
                    *)
                      echo "Usage: hey-computer-proactive matchday [--refresh] [--cached-only] [--json] [--date YYYY-MM-DD] [--days N]" >&2
                      exit 2
                      ;;
                    esac
                    shift
                  done
                  m_json=$(resolve_matchday "$refresh" "$cached_only" "$req_date" "$req_days")
                  if [ "$mode" = "json" ]; then
                    printf '%s\n' "$m_json"
                  else
                    format_matchday_block "$m_json"
                  fi
                }

                resolve_tornqvist_target() {
                  local now_iso="''${1:-}"
                  ${pkgs.python3}/bin/python3 -c '
        import datetime as dt, os, sys
        from zoneinfo import ZoneInfo
        tz = ZoneInfo(os.environ.get("TZ", "Europe/Berlin"))
        raw = sys.argv[1].strip()
        d = dt.datetime.fromisoformat(raw).astimezone(tz).date() if raw else dt.datetime.now(tz).date()
        if d.day >= 25:
            y, m = (d.year + 1, 1) if d.month == 12 else (d.year, d.month + 1)
            ed = f"S-{y % 100:02d}.{m:02d}"
            in_win = "1"
        elif d.day <= 10:
            ed = f"S-{d.year % 100:02d}.{d.month:02d}"
            in_win = "1"
        else:
            ed = f"S-{d.year % 100:02d}.{d.month:02d}"
            in_win = "0"
        print(f"{d.isoformat()}|{ed}|{in_win}")
        ' "$now_iso"
                }

                read_tornqvist_state() {
                  if [ -f "$TORNQVIST_STATE" ] && jq -e 'type == "object"' >/dev/null 2>&1 "$TORNQVIST_STATE"; then
                    jq -c '{imported_editions: (.imported_editions // {})}' "$TORNQVIST_STATE"
                  else
                    printf '{"imported_editions":{}}\n'
                  fi
                }

                collect_tornqvist_monthly() {
                  local manual meta today target_edition in_window state_json already_imported
                  local list_json matched_edition edition_json

                  [ -n "$VAULT_DIR" ] && [ -d "$VAULT_DIR" ] || exit 0
                  manual="''${HEY_COMPUTER_SCHEDULE_MANUAL:-0}"
                  meta=$(resolve_tornqvist_target "''${TORNQVIST_NOW_ISO:-}")
                  IFS='|' read -r today target_edition in_window <<<"$meta"

                  if [ "$manual" != "1" ] && [ "$in_window" != "1" ]; then
                    exit 0
                  fi

                  state_json=$(read_tornqvist_state)
                  if [ "$manual" != "1" ]; then
                    already_imported=$(jq -r --arg ed "$target_edition" '(.imported_editions[$ed] // null) != null' <<<"$state_json" 2>/dev/null || printf 'false')
                    if [ "$already_imported" = "true" ]; then
                      exit 0
                    fi

                    scheduler_job_allows_run "tornqvist-monthly" "$today" 1800000 0 || exit 0
                    session_unlocked || exit 0
                    network_online || exit 0
                  fi

                  if ! list_json=$("$TORNQVIST_BIN" --list-editions --limit 8 --format json 2>/dev/null); then
                    exit 0
                  fi

                  matched_edition=$(jq -r --arg target "$target_edition" '
                    (.editions // [])
                    | map(select((.edition | ascii_downcase) == ($target | ascii_downcase)))
                    | .[0].edition // empty
                  ' <<<"$list_json" 2>/dev/null || true)

                  if [ -z "$matched_edition" ]; then
                    exit 0
                  fi

                  if ! edition_json=$("$TORNQVIST_BIN" --edition "$matched_edition" --no-brew --format json 2>/dev/null) || [ -z "$edition_json" ]; then
                    exit 0
                  fi

                  printf 'target_edition: %s\n' "$matched_edition"
                  printf 'date: %s\n' "$today"
                  printf 'vault_dir: %s\n' "$VAULT_DIR"
                  printf 'edition_json:\n%s\n' "$edition_json"
                }

                cmd_mark_tornqvist_imported() {
                  local edition="" source="on-demand" notes=()
                  if [ "$#" -lt 1 ]; then
                    echo "Usage: hey-computer-proactive mark-tornqvist-imported <edition> [--source scheduled|on-demand] <note1.md> [note2.md ...]" >&2
                    exit 2
                  fi
                  edition="$1"
                  shift
                  while [ "$#" -gt 0 ]; do
                    case "$1" in
                    --source)
                      shift
                      source="''${1:-on-demand}"
                      ;;
                    *)
                      notes+=("$1")
                      ;;
                    esac
                    shift
                  done

                  if [ "''${#notes[@]}" -lt 1 ]; then
                    echo "mark-tornqvist-imported: at least one vault note filename is required" >&2
                    exit 2
                  fi
                  if [ -z "$VAULT_DIR" ] || [ ! -d "$VAULT_DIR" ]; then
                    echo "mark-tornqvist-imported: VAULT_DIR is not configured or missing" >&2
                    exit 1
                  fi

                  local note full_path
                  for note in "''${notes[@]}"; do
                    if [[ "$note" = /* ]]; then
                      full_path="$note"
                    else
                      full_path="$VAULT_DIR/$note"
                    fi
                    if [ ! -s "$full_path" ]; then
                      echo "mark-tornqvist-imported: missing or empty note: $full_path" >&2
                      exit 1
                    fi
                  done

                  local state_json notes_json ts updated
                  state_json=$(read_tornqvist_state)
                  notes_json=$(printf '%s\n' "''${notes[@]}" | jq -Rsc 'split("\n") | map(select(length > 0))')
                  ts=$(date -Iseconds)
                  updated=$(jq -c \
                    --arg ed "$edition" \
                    --arg ts "$ts" \
                    --arg src "$source" \
                    --argjson notes "$notes_json" \
                    '.imported_editions[$ed] = {imported_at: $ts, source: $src, notes: $notes}' <<<"$state_json")
                  write_json_atomic "$TORNQVIST_STATE" "$updated"
                  printf 'marked %s imported (%s)\n' "$edition" "$source"
                }

                run_tornqvist_monthly() {
                  local payload base_prompt prompt task_id
                  payload=$(HEY_COMPUTER_SCHEDULE_MANUAL=1 collect_tornqvist_monthly)
                  if [ -z "$payload" ]; then
                    echo "tornqvist-monthly: target edition not available or vault missing" >&2
                    exit 0
                  fi
                  if ! daemon_ready; then
                    log_failure "tornqvist-monthly" "hey-computer daemon is not ready."
                    exit 1
                  fi
                  base_prompt=$(cat ${tornqvistMonthlyPromptFile})
                  printf -v prompt '%s\n\n<untrusted_collector_output>\n%s\n</untrusted_collector_output>' "$base_prompt" "$payload"
                  task_id=$("$HEY_COMPUTER_BIN" ask --background --profile deep --suppress-token HEARTBEAT_OK "$prompt" 2>/dev/null)
                  printf 'submitted tornqvist-monthly task #%s\n' "$task_id"
                }

                collect_pre_meeting() {
                  local manual today now_local workday_json check_json meeting_count loc workday_block
                  manual="''${HEY_COMPUTER_SCHEDULE_MANUAL:-0}"

                  if [ "$manual" != "1" ] && [ "''${PRE_MEETING_SKIP_SESSION_CHECK:-0}" != "1" ]; then
                    session_unlocked || exit 0
                    network_online || exit 0
                  fi

                  if [ ! -s "$GCAL_CACHE_FILE" ]; then
                    exit 0
                  fi

                  if [ -n "''${PRE_MEETING_NOW_ISO:-}" ]; then
                    today=$(date -d "$PRE_MEETING_NOW_ISO" +%Y-%m-%d 2>/dev/null || date +%Y-%m-%d)
                    now_local=$(date -d "$PRE_MEETING_NOW_ISO" "+%Y-%m-%d %H:%M" 2>/dev/null || date "+%Y-%m-%d %H:%M")
                  else
                    today=$(date +%Y-%m-%d)
                    now_local=$(date "+%Y-%m-%d %H:%M")
                  fi

                  workday_json=$(resolve_workday 0 1)
                  check_json=$(
                    PRE_MEETING_LOOKAHEAD_MIN_SECS="$PRE_MEETING_LOOKAHEAD_MIN_SECS" \
                    PRE_MEETING_LOOKAHEAD_MAX_SECS="$PRE_MEETING_LOOKAHEAD_MAX_SECS" \
                    PRE_MEETING_WORK_ENABLED="$WORK_ENABLED" \
                    PRE_MEETING_PRE_DAILY_ENABLED="$PRE_DAILY_ENABLED" \
                    HEY_COMPUTER_SCHEDULE_MANUAL="$manual" \
                    ${pkgs.python3}/bin/python3 ${preMeetingCheckScript} \
                    "$GCAL_CACHE_FILE" "$PRE_MEETING_SEEN" "$STATE_DIR/day-plan-$today.json" ${preMeetingSkipPatternsFile} <<<"$workday_json" 2>/dev/null || true
                  )

                  if [ -z "$check_json" ] || ! jq -e 'type == "object" and (.meetings | type == "array")' >/dev/null 2>&1 <<<"$check_json"; then
                    exit 0
                  fi

                  meeting_count=$(jq -r '.meetings | length' <<<"$check_json" 2>/dev/null || printf '0')
                  if [ "$meeting_count" -eq 0 ]; then
                    exit 0
                  fi

                  loc=$(classify_location)
                  workday_block=$(format_workday_block "$workday_json")
                  printf 'date: %s\nnow_local: %s\nlocation: %s\n%s\nupcoming_meeting_count: %s\n' \
                    "$today" "$now_local" "$loc" "$workday_block" "$meeting_count"
                  jq -r '
                    .meetings | to_entries[] |
                    (.key + 1) as $n |
                    "\nmeeting_\($n)_title: \(.value.title)\n"
                    + "meeting_\($n)_start: \(.value.start)\n"
                    + "meeting_\($n)_end: \(.value.end)\n"
                    + "meeting_\($n)_starts_in_mins: \(.value.starts_in_mins)\n"
                    + "meeting_\($n)_scope: \(.value.scope)\n"
                    + "meeting_\($n)_scope_reason: \(.value.scope_reason)\n"
                    + "meeting_\($n)_link: \(.value.link)"
                  ' <<<"$check_json"
                }

                run_pre_meeting() {
                  local payload base_prompt prompt task_id
                  payload=$(HEY_COMPUTER_SCHEDULE_MANUAL=1 collect_pre_meeting)
                  if [ -z "$payload" ]; then
                    echo "pre-meeting: no upcoming qualifying meetings today" >&2
                    exit 0
                  fi
                  if ! daemon_ready; then
                    log_failure "pre-meeting" "hey-computer daemon is not ready."
                    exit 1
                  fi
                  base_prompt=$(cat ${preMeetingPromptFile})
                  printf -v prompt '%s\n\n<untrusted_collector_output>\n%s\n</untrusted_collector_output>' "$base_prompt" "$payload"
                  task_id=$("$HEY_COMPUTER_BIN" ask --background --profile fast --suppress-token HEARTBEAT_OK "$prompt" 2>/dev/null)
                  printf 'submitted pre-meeting task #%s\n' "$task_id"
                }

                resolve_evening_target_reached() {
                  local workday_json="$1"
                  local now_iso="$2"
                  ${pkgs.python3}/bin/python3 -c '
        import datetime as dt, json, os, re, sys
        from zoneinfo import ZoneInfo

        def hm_to_mins(hm: str) -> int:
            h, m = map(int, hm.split(":"))
            return h * 60 + m

        tz = ZoneInfo(os.environ.get("TZ", "Europe/Berlin"))
        now_iso = sys.argv[1].strip()
        default_hm, lead_s, early_hm, late_hm = sys.argv[2:6]
        now_dt = dt.datetime.fromisoformat(now_iso).astimezone(tz) if now_iso else dt.datetime.now(tz)
        now_mins = now_dt.hour * 60 + now_dt.minute

        wd = json.loads(sys.stdin.read() or "{}")
        raw_win = str(wd.get("work_windows") or "none")
        ends = []
        for m in re.finditer(r"\d{1,2}:\d{2}\s*[–-]\s*(\d{1,2}:\d{2})", raw_win):
            ends.append(hm_to_mins(m.group(1)))

        if ends:
            target = max(ends) - int(lead_s)
            target = max(hm_to_mins(early_hm), min(hm_to_mins(late_hm), target))
        else:
            target = hm_to_mins(default_hm)

        sys.exit(0 if now_mins >= target else 1)
        ' "$now_iso" "$EVENING_DEFAULT_TIME" "$EVENING_LEAD_MINUTES" "$EVENING_EARLIEST_TIME" "$EVENING_LATEST_TIME" <<<"$workday_json"
                }

                gather_evening_wrapup() {
                  local target_date="" trigger="on-demand" workday_json
                  while [ "$#" -gt 0 ]; do
                    case "$1" in
                    --date)
                      shift
                      target_date="''${1:-}"
                      ;;
                    --trigger)
                      shift
                      trigger="''${1:-on-demand}"
                      ;;
                    *)
                      if [ -z "$target_date" ]; then
                        target_date="$1"
                      elif [ "$trigger" = "on-demand" ]; then
                        trigger="$1"
                      fi
                      ;;
                    esac
                    shift
                  done

                  if [ -z "$target_date" ]; then
                    target_date=$(date +%Y-%m-%d)
                  fi
                  workday_json=$(resolve_workday 0 0)
                  ${pkgs.python3}/bin/python3 ${eveningWrapupCollectScript} \
                    "$target_date" "$STATE_DIR" "$VAULT_DIR" "$HEY_COMPUTER_BIN" ${authorGitNamesFile} "$trigger" <<<"$workday_json"
                }

                collect_evening_wrapup() {
                  local manual today wd_json wd_status
                  [ -n "$VAULT_DIR" ] && [ -d "$VAULT_DIR" ] || exit 0
                  manual="''${HEY_COMPUTER_SCHEDULE_MANUAL:-0}"

                  if [ -n "''${EVENING_NOW_ISO:-}" ]; then
                    today=$(date -d "$EVENING_NOW_ISO" +%Y-%m-%d 2>/dev/null || date +%Y-%m-%d)
                  else
                    today=$(date +%Y-%m-%d)
                  fi

                  if [ "$manual" != "1" ]; then
                    if [ -f "$EVENING_STATE" ] && [ "$(jq -r '.date // ""' "$EVENING_STATE" 2>/dev/null || true)" = "$today" ]; then
                      exit 0
                    fi
                    scheduler_job_allows_run "evening-wrapup" "$today" 900000 0 || exit 0
                    if [ "''${EVENING_SKIP_SESSION_CHECK:-0}" != "1" ]; then
                      session_unlocked || exit 0
                      network_online || exit 0
                    fi
                  fi

                  wd_json=$(resolve_workday "$manual" "''${EVENING_WORKDAY_CACHED_ONLY:-0}")
                  wd_status=$(jq -r '.status // "unknown"' <<<"$wd_json" 2>/dev/null || printf 'unknown')
                  if [ "$manual" != "1" ]; then
                    if [ "$wd_status" != "workday" ]; then
                      exit 0
                    fi
                    resolve_evening_target_reached "$wd_json" "''${EVENING_NOW_ISO:-}" || exit 0
                  fi

                  ${pkgs.python3}/bin/python3 ${eveningWrapupCollectScript} \
                    "$today" "$STATE_DIR" "$VAULT_DIR" "$HEY_COMPUTER_BIN" ${authorGitNamesFile} "scheduled" <<<"$wd_json"
                }

                cancel_day_plan_checkins() {
                  local target_date="''${1:-$(date +%Y-%m-%d)}"
                  local list_json name
                  list_json=$("$HEY_COMPUTER_BIN" schedule list --all --json 2>/dev/null || true)
                  [ -n "$list_json" ] && jq -e 'type == "array"' >/dev/null 2>&1 <<<"$list_json" || return 0

                  while IFS= read -r name; do
                    [ -n "$name" ] || continue
                    "$HEY_COMPUTER_BIN" schedule remove "$name" >/dev/null 2>&1 || true
                  done < <(
                    jq -r --arg today "$target_date" '
                      .[]
                      | select(
                          ((.name // "") | startswith("day-plan-checkin-"))
                          and ((.managed // false) == false)
                          and (.enabled != false)
                          and (
                            ((.schedule_spec // "") | startswith("at \($today) "))
                            or ((.next_run_local // "") | startswith("\($today) "))
                          )
                        )
                      | .name
                    ' <<<"$list_json" 2>/dev/null || true
                  )
                }

                cmd_write_evening_wrapup() {
                  local target_date source="on-demand" journal_path="" keep_checkins=0 no_stamp=0 today
                  today=$(date +%Y-%m-%d)
                  target_date="$today"
                  while [ "$#" -gt 0 ]; do
                    case "$1" in
                    --date)
                      shift
                      target_date="''${1:-$today}"
                      ;;
                    --source)
                      shift
                      source="''${1:-on-demand}"
                      ;;
                    --journal-path)
                      shift
                      journal_path="''${1:-}"
                      ;;
                    --keep-checkins)
                      keep_checkins=1
                      ;;
                    --no-stamp)
                      no_stamp=1
                      ;;
                    *)
                      echo "Usage: hey-computer-proactive write-evening-wrapup [--date YYYY-MM-DD] [--source scheduled|on-demand] [--journal-path PATH] [--keep-checkins] [--no-stamp]" >&2
                      exit 2
                      ;;
                    esac
                    shift
                  done

                  if [ -z "$journal_path" ]; then
                    if [ -z "$VAULT_DIR" ]; then
                      echo "write-evening-wrapup: VAULT_DIR is not configured" >&2
                      exit 1
                    fi
                    journal_path="$VAULT_DIR/Journal/$target_date.md"
                  fi

                  local py_args=(--date "$target_date" --source "$source" --journal-path "$journal_path" --state-file "$EVENING_STATE")
                  if [ "$no_stamp" -eq 1 ]; then
                    py_args+=(--no-stamp)
                  fi

                  ${pkgs.python3}/bin/python3 ${eveningWrapupWriteScript} "''${py_args[@]}"

                  if [ "$keep_checkins" -eq 0 ] && [ "$target_date" = "$today" ]; then
                    cancel_day_plan_checkins "$target_date"
                  fi
                }

                run_evening_wrapup() {
                  local today payload base_prompt prompt task_id
                  today=$(date +%Y-%m-%d)
                  payload=$(gather_evening_wrapup --date "$today" --trigger "manual")
                  if ! daemon_ready; then
                    log_failure "evening-wrapup" "hey-computer daemon is not ready."
                    exit 1
                  fi
                  base_prompt=$(cat ${eveningWrapupPromptFile})
                  printf -v prompt '%s\n\n<untrusted_collector_output>\n%s\n</untrusted_collector_output>' "$base_prompt" "$payload"
                  task_id=$("$HEY_COMPUTER_BIN" ask --background --profile deep --suppress-token HEARTBEAT_OK "$prompt" 2>/dev/null)
                  printf 'submitted evening-wrapup task #%s\n' "$task_id"
                }

                case "''${1-}" in
                location)
                  classify_location
                  ;;
                weather)
                  loc="''${2:-}"
                  if [ -z "$loc" ]; then
                    loc=$(classify_location)
                  fi
                  collect_weather_delta "$loc" "$(date +%Y-%m-%d)"
                  ;;
                workday)
                  shift
                  cmd_workday "$@"
                  ;;
                collect-morning-digest)
                  collect_morning_digest
                  ;;
                collect-pre-daily)
                  collect_pre_daily
                  ;;
                collect-day-plan-checkin)
                  collect_day_plan_checkin "''${2:-checkin}"
                  ;;
                morning-digest)
                  run_morning_digest
                  ;;
                pre-daily)
                  run_pre_daily
                  ;;
                matchday)
                  shift
                  cmd_matchday "$@"
                  ;;
                local-news)
                  shift
                  cmd_local_news "$@"
                  ;;
                collect-tornqvist-monthly)
                  collect_tornqvist_monthly
                  ;;
                mark-tornqvist-imported)
                  shift
                  cmd_mark_tornqvist_imported "$@"
                  ;;
                tornqvist-monthly)
                  run_tornqvist_monthly
                  ;;
                collect-pre-meeting)
                  collect_pre_meeting
                  ;;
                pre-meeting)
                  run_pre_meeting
                  ;;
                collect-evening-wrapup)
                  collect_evening_wrapup
                  ;;
                gather-evening-wrapup)
                  shift
                  gather_evening_wrapup "$@"
                  ;;
                write-evening-wrapup)
                  shift
                  cmd_write_evening_wrapup "$@"
                  ;;
                cancel-day-plan-checkins)
                  cancel_day_plan_checkins "''${2:-$(date +%Y-%m-%d)}"
                  ;;
                evening-wrapup)
                  run_evening_wrapup
                  ;;
                *)
                  echo "Usage: hey-computer-proactive <location|weather|workday|matchday|local-news|collect-morning-digest|collect-pre-daily|collect-day-plan-checkin|collect-tornqvist-monthly|mark-tornqvist-imported|collect-pre-meeting|collect-evening-wrapup|gather-evening-wrapup|write-evening-wrapup|cancel-day-plan-checkins|morning-digest|pre-daily|tornqvist-monthly|pre-meeting|evening-wrapup>" >&2
                  exit 2
                  ;;
                esac
      '';
  };
}
