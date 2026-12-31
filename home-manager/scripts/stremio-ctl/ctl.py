"""Titles, subtitles, watch progress and the watchlist of Stremio (see skill.md)."""
import argparse
import html
import json
import os
import re
import signal
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
from datetime import datetime
from zoneinfo import ZoneInfo

WATCHLIST_URL = os.environ.get("STREMIO_WATCHLIST_URL", "https://watchlist.niveri.dev").rstrip("/")
TOKEN_FILE = os.environ.get("STREMIO_WATCHLIST_TOKEN_FILE", "/run/agenix/stremio-watchlist-api-token")
CINEMETA = "https://v3-cinemeta.strem.io"
OPENSUBTITLES = "https://opensubtitles-v3.strem.io"
CCC = os.environ.get("CCC_STREMIO_URL", "https://ccc-stremio.niveri.dev").rstrip("/")
MEDIATHEK = "https://mediathekviewweb.de/api/query"
TZ = ZoneInfo("Europe/Berlin")
UA = "stremio-ctl/1.0"
TIMEOUT = 30
MAX_DOWNLOAD = 10_000_000
# More than this goes only into the file.
MAX_INLINE = 12_000
LANGUAGES = {"en": "eng", "de": "deu", "ger": "deu", "fr": "fra", "fre": "fra", "es": "spa"}


class CtlError(Exception):
    pass


# ---- HTTP ----

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *_):
        return None


def http(url, method="GET", body=None, headers=None, follow=True):
    data = None
    headers = {"User-Agent": UA, **(headers or {})}
    if body is not None:
        data = json.dumps(body).encode()
        headers.setdefault("Content-Type", "application/json")
    request = urllib.request.Request(url, data=data, method=method, headers=headers)
    host = urllib.parse.urlsplit(url).netloc
    opener = urllib.request.build_opener(*([] if follow else [NoRedirect]))
    for attempt in range(2):
        try:
            with opener.open(request, timeout=TIMEOUT) as response:
                raw = response.read(MAX_DOWNLOAD + 1)
            if len(raw) > MAX_DOWNLOAD:
                raise CtlError(f"{host}: the answer is too large")
            return raw
        except urllib.error.HTTPError as err:
            if err.code >= 500 and attempt == 0 and method == "GET":
                time.sleep(1)
                continue
            try:
                message = json.loads(err.read(4096))["error"]
            except (ValueError, KeyError, TypeError):
                message = f"HTTP {err.code}"
            raise CtlError(f"{host}: {message}") from None
        except (urllib.error.URLError, TimeoutError, ConnectionError) as err:
            if attempt == 0 and method == "GET":
                continue
            raise CtlError(f"{host}: {getattr(err, 'reason', None) or err}") from None


def get_json(url, **kwargs):
    try:
        return json.loads(http(url, **kwargs))
    except ValueError:
        raise CtlError(f"{urllib.parse.urlsplit(url).netloc}: the answer is not JSON") from None


def api(method, path, body=None):
    try:
        with open(TOKEN_FILE, encoding="utf-8") as file:
            token = file.read().strip()
    except OSError as err:
        raise CtlError(f"cannot read the watchlist token: {err.strerror} ({TOKEN_FILE})") from None
    return get_json(f"{WATCHLIST_URL}/api{path}", method=method, body=body, headers={"Authorization": f"Bearer {token}"})


def quote(value):
    return urllib.parse.quote(value, safe="")


# ---- Subtitles ----

def parse_clock(value):
    """Seconds of 1:02:03, 62:03 or 3723."""
    if not re.fullmatch(r"\d+(:\d{1,2}){0,2}(\.\d+)?", value):
        raise argparse.ArgumentTypeError(f"not a time: {value} (use H:MM:SS, MM:SS or seconds)")
    seconds = 0.0
    for part in value.split(":"):
        seconds = seconds * 60 + float(part)
    return seconds


def clock(seconds):
    seconds = int(seconds)
    return f"{seconds // 3600}:{seconds // 60 % 60:02}:{seconds % 60:02}"


def clean(text):
    text = re.sub(r"\{\\[^}]*\}|<[^>]*>", "", text)
    return re.sub(r"\s+", " ", html.unescape(text)).strip()


def cue_seconds(value):
    match = re.fullmatch(r"(?:(\d+):)?(\d{1,2}):(\d{2})[.,](\d{1,3})", value.strip())
    if not match:
        return None
    hours, minutes, seconds, fraction = match.groups()
    return int(hours or 0) * 3600 + int(minutes) * 60 + int(seconds) + float(f"0.{fraction}")


def parse_srt_or_vtt(text):
    cues = []
    for block in re.split(r"\n\s*\n", text.replace("\r\n", "\n").replace("\r", "\n")):
        lines = block.strip("\n").split("\n")
        at = next((i for i, line in enumerate(lines) if "-->" in line), None)
        if at is None:
            continue
        start, _, end = lines[at].partition("-->")
        begin, finish = cue_seconds(start), cue_seconds((end.split() or [""])[0])
        content = clean(" ".join(lines[at + 1:]))
        if begin is not None and content:
            cues.append((begin, finish if finish is not None else begin, content))
    return cues


def ttml_seconds(value):
    match = re.fullmatch(r"(\d+):(\d{2}):(\d{2})(?:[.:](\d+))?", value or "")
    if match:
        hours, minutes, seconds, fraction = match.groups()
        # After a colon come frames, which do not matter here.
        part = float(f"0.{fraction}") if fraction and "." in value else 0
        return int(hours) * 3600 + int(minutes) * 60 + int(seconds) + part
    match = re.fullmatch(r"(\d+(?:\.\d+)?)s", value or "")
    return float(match.group(1)) if match else None


def ttml_text(node):
    parts = [node.text or ""]
    for child in node:
        parts.append(" " if child.tag.endswith("}br") or child.tag == "br" else ttml_text(child))
        parts.append(child.tail or "")
    return "".join(parts)


def parse_ttml(text):
    if "<!DOCTYPE" in text or "<!ENTITY" in text:
        raise CtlError("the subtitle file declares entities, which none of the broadcasters do")
    try:
        root = ET.fromstring(text.lstrip("\ufeff").encode())
    except ET.ParseError as err:
        raise CtlError(f"the subtitle file is not valid XML: {err}") from None
    cues = []
    for node in root.iter():
        if node.tag.rpartition("}")[2] != "p":
            continue
        begin, end = ttml_seconds(node.get("begin")), ttml_seconds(node.get("end"))
        content = re.sub(r"\s+", " ", ttml_text(node)).strip()
        if begin is not None and content:
            cues.append((begin, end if end is not None else begin, content))
    # Broadcast files start their clock at 10:00:00.
    if cues and min(cue[0] for cue in cues) >= 36_000:
        cues = [(begin - 36_000, end - 36_000, content) for begin, end, content in cues]
    return cues


def decode(raw):
    for encoding in ("utf-8-sig", "cp1252"):
        try:
            return raw.decode(encoding)
        except UnicodeDecodeError:
            continue
    return raw.decode("utf-8", "replace")


def parse_subtitles(raw):
    text = decode(raw)
    is_xml = re.match(r"\s*<(\?xml|tt[ :>])", text)
    cues = parse_ttml(text) if is_xml else parse_srt_or_vtt(text)
    if not cues:
        raise CtlError("the file has no subtitles that can be read")
    return sorted(cues)


def paragraphs(cues, max_seconds=30, max_chars=400):
    """Joins cues to lines with one time each, which is a third of the size and reads better."""
    lines = []
    begin, parts = 0, []
    for start, _, content in cues:
        if parts and (start - begin > max_seconds or sum(map(len, parts)) > max_chars):
            lines.append((begin, " ".join(parts)))
            parts = []
        if not parts:
            begin = start
        if not parts or parts[-1] != content:
            parts.append(content)
    if parts:
        lines.append((begin, " ".join(parts)))
    return lines


def render(cues):
    return "".join(f"[{clock(begin)}] {text}\n" for begin, text in paragraphs(cues))


def subtitle_tracks(title_id, season=None, episode=None):
    if title_id.startswith("ccc:event:"):
        url = f"{CCC}/subtitles/movie/{quote(title_id)}.json"
    elif re.fullmatch(r"tt\d+", title_id):
        if season is None:
            url = f"{OPENSUBTITLES}/subtitles/movie/{title_id}.json"
        else:
            url = f"{OPENSUBTITLES}/subtitles/series/{title_id}:{season}:{episode}.json"
    elif title_id.startswith("mediathek:"):
        raise CtlError('for ARD/ZDF run: stremio-ctl mediathek "<title>", then: stremio-ctl subs <subtitle address>')
    else:
        raise CtlError("subtitles need an id that starts with tt or ccc:event:, or an https address")
    return get_json(url).get("subtitles") or []


def fetch_cues(title_id, season, episode, languages, pick=0):
    """The cues of the best track, and what it is."""
    if title_id.startswith("https://"):
        return parse_subtitles(http(title_id)), "given address"
    tracks = subtitle_tracks(title_id, season, episode)
    if not tracks:
        raise CtlError("there are no subtitles for this")
    wanted = [LANGUAGES.get(code, code) for code in languages]
    # A talk has one or two tracks, and one in another language is better than none.
    if not wanted and title_id.startswith("ccc:"):
        wanted = [tracks[0]["lang"]]
    for language in wanted or ["eng"]:
        matching = [track for track in tracks if track.get("lang") == language]
        if matching:
            if pick >= len(matching):
                raise CtlError(f"there are only {len(matching)} tracks in {language}")
            track = matching[pick]
            release = track.get("movieReleaseName") or track.get("subtitleFileName") or ""
            label = f"{language}, track {pick} of {len(matching)}{', ' + release if release else ''}"
            return parse_subtitles(http(track["url"])), label
    available = ", ".join(sorted({track.get("lang", "?") for track in tracks}))
    raise CtlError(f"no subtitles in {', '.join(wanted or ['eng'])}; there are: {available}")


def save(name, text):
    folder = os.environ.get("HEY_COMPUTER_ARTIFACTS_DIR")
    if folder:
        os.makedirs(folder, exist_ok=True)
    slug = re.sub(r"[^A-Za-z0-9]+", "-", name).strip("-")[:80]
    handle, path = tempfile.mkstemp(prefix=f"subs-{slug}-", suffix=".txt", dir=folder)
    with os.fdopen(handle, "w", encoding="utf-8") as file:
        file.write(text)
    return path


# ---- Commands ----

def parse_episode(value):
    match = re.fullmatch(r"[sS]?(\d+)(?:[eE:x])(\d+)", value)
    if not match:
        raise argparse.ArgumentTypeError(f"not an episode: {value} (use 1:3 or s01e03)")
    return int(match.group(1)), int(match.group(2))


def cmd_search(args):
    query = {"q": args.query}
    if args.type:
        query["type"] = args.type
    data = api("GET", f"/search?{urllib.parse.urlencode(query)}")
    if args.json:
        return data
    for hit in data["results"][:args.limit]:
        year = f" ({hit['release_info']})" if hit["release_info"] else ""
        listed = f"  <{hit['watchlist']} on the watchlist>" if hit["watchlist"] else ""
        print(f"{hit['type']:6}  {hit['name']}{year}  [{hit['source']}]{listed}\n        {hit['id']}")
    if not data["results"]:
        print("Nothing found.")
    if data["failed"]:
        print(f"No answer from: {', '.join(data['failed'])}", file=sys.stderr)


def title_meta(title_id):
    if title_id.startswith("ccc:"):
        tries, base = [("series" if title_id.startswith("ccc:conf:") else "movie", True)], CCC
    elif re.fullmatch(r"tt\d+", title_id):
        # Many titles have an unrelated answer as the other type. It comes with a redirect, and so do
        # both answers for titles that are not well known.
        tries, base = [(kind, follow) for follow in (False, True) for kind in ("series", "movie")], CINEMETA
    else:
        raise CtlError("info needs an id that starts with tt or ccc:")
    for kind, follow in tries:
        try:
            meta = get_json(f"{base}/meta/{kind}/{quote(title_id)}.json", follow=follow).get("meta")
        except CtlError:
            if (kind, follow) == tries[-1]:
                raise
            continue
        if meta and meta.get("name") and meta.get("id") == title_id and (kind == "movie" or meta.get("videos")):
            return meta
    raise CtlError("no such title")


def cmd_info(args):
    meta = title_meta(args.id)
    if args.json:
        return meta
    print(f"{meta['name']} ({meta.get('releaseInfo') or '?'})  {meta.get('type')}  {args.id}")
    for label, key in (("Runtime", "runtime"), ("Rating", "imdbRating")):
        if meta.get(key):
            print(f"{label}: {meta[key]}")
    for label, key in (("Genres", "genres"), ("By", "director"), ("Cast", "cast")):
        if meta.get(key):
            print(f"{label}: {', '.join(map(str, meta[key][:8]))}")
    if meta.get("description"):
        print(f"\n{meta['description']}")
    videos = [video for video in meta.get("videos") or [] if video.get("season") is not None]
    if args.season is None:
        seasons = {}
        for video in videos:
            seasons[video["season"]] = seasons.get(video["season"], 0) + 1
        if seasons:
            print("\n" + ", ".join(f"season {season}: {count}" for season, count in sorted(seasons.items())))
        return None
    print()
    for video in sorted(videos, key=lambda video: video.get("episode") or 0):
        if video["season"] == args.season:
            name = video.get("name") or video.get("title") or ""
            aired = (video.get("released") or "")[:10]
            print(f"{args.season}:{video.get('episode')}  {name}  ({aired})")
            if args.overview and video.get("overview"):
                print(f"      {video['overview']}")


def find_in(cues, pattern, context):
    try:
        regex = re.compile(pattern, re.IGNORECASE)
    except re.error as err:
        raise CtlError(f"not a valid pattern: {err}") from None
    keep, hits = set(), 0
    for i, cue in enumerate(cues):
        # A sentence often goes over two cues.
        both = cue[2] + (" " + cues[i + 1][2] if i + 1 < len(cues) else "")
        if regex.search(cue[2]) or (regex.search(both) and not regex.search(cues[i + 1][2])):
            hits += 1
            keep.update(range(max(0, i - context), min(len(cues), i + context + 2)))
    lines, last = [], None
    for i in sorted(keep):
        if last is not None and i != last + 1:
            lines.append("…")
        lines.append(f"[{clock(cues[i][0])}] {cues[i][2]}")
        last = i
    return hits, "\n".join(lines) + "\n"


def cmd_subs(args):
    season, episode = args.episode or (None, None)
    if args.tracks:
        tracks = subtitle_tracks(args.id, season, episode)
        if args.json:
            return tracks
        counts = {}
        for track in tracks:
            counts[track.get("lang", "?")] = counts.get(track.get("lang", "?"), 0) + 1
        print(", ".join(f"{lang}: {count}" for lang, count in sorted(counts.items())) or "No subtitles.")
        return None
    cues, label = fetch_cues(args.id, season, episode, args.lang, args.pick)
    length = cues[-1][1]
    cues = [cue for cue in cues if cue[1] >= args.start and (args.end is None or cue[0] <= args.end)]
    print(f"Subtitles: {label}. They end at {clock(length)}.")
    if args.find:
        hits, text = find_in(cues, args.find, args.context)
        print(f"{hits} matches\n{text}" if hits else "No match.")
        return None
    text = render(cues)
    if not text:
        raise CtlError("there is nothing in this range")
    name = args.id if args.episode is None else f"{args.id}-s{season:02}e{episode:02}"
    print(f"File: {save(name, text)} ({len(text)} characters)")
    if len(text) <= MAX_INLINE:
        print(f"\n{text}", end="")


def cmd_mediathek(args):
    queries = [{"fields": ["title", "topic"], "query": args.query}]
    if args.channel:
        queries.append({"fields": ["channel"], "query": args.channel})
    body = {"queries": queries, "sortBy": "timestamp", "sortOrder": "desc", "future": False, "offset": 0, "size": args.limit}
    # The API only takes its JSON as text.
    data = get_json(MEDIATHEK, method="POST", body=body, headers={"Content-Type": "text/plain"})
    results = (data.get("result") or {}).get("results")
    if results is None:
        raise CtlError(f"mediathekviewweb.de: {data.get('err') or 'unexpected answer'}")
    if args.json:
        return results
    for film in results:
        aired = datetime.fromtimestamp(film["timestamp"], TZ).strftime("%Y-%m-%d")
        print(f"{film['title']}  [{film['channel']}, {film['topic']}]  {aired}, {clock(film['duration'] or 0)}")
        print(f"        subtitles: {film.get('url_subtitle') or 'none'}")
    if not results:
        print("Nothing found.")


def progress_of(title_id=None):
    entries = api("GET", "/progress")["progress"]
    return entries if title_id is None else [entry for entry in entries if entry["id"] == title_id]


def describe_progress(entry):
    where = ""
    if entry["episode"] is not None:
        season = f"{entry['season']}:" if entry["season"] is not None else "episode "
        where = f"  {season}{entry['episode']}"
    position = f"  at {clock(entry['position_seconds'])} of {clock(entry['duration_seconds'])}" if entry["position_seconds"] else ""
    seen = f"  watched {entry['times_watched']}x" if entry["times_watched"] and entry["type"] == "movie" else ""
    when = datetime.fromisoformat(entry["last_watched"].replace("Z", "+00:00")).astimezone(TZ)
    return f"{entry['name']}{where}{position}{seen}  (last played {when:%Y-%m-%d %H:%M})\n        {entry['id']}"


def cmd_progress(args):
    entries = progress_of(args.id)[:args.limit]
    if args.json:
        return entries
    print("\n".join(map(describe_progress, entries)) or "Never played.")


def cmd_recap(args):
    entries = progress_of(args.id)
    if not entries:
        raise CtlError("this was never played")
    entry = entries[0]
    if entry["episode"] is None or entry["season"] is None:
        raise CtlError("recap is for series; for a film use: subs <id> --to <position from progress>")
    here = (entry["season"], entry["episode"])
    videos = title_meta(args.id).get("videos") or []
    order = sorted((v["season"], v["episode"]) for v in videos if v.get("season") and v.get("episode"))
    if here not in order:
        raise CtlError(f"the episode played last ({here[0]}:{here[1]}) is not in the episode list")
    at = order.index(here)
    print(describe_progress(entry))
    print("Everything after this point is a spoiler.\n")
    for season, episode in order[max(0, at - args.episodes):at + 1]:
        current = (season, episode) == here
        # Stremio puts the position to 1 ms when the episode before it has ended.
        if current and entry["position_seconds"] == 0:
            print(f"{season}:{episode}  not started")
            continue
        try:
            cues, label = fetch_cues(args.id, season, episode, args.lang)
        except CtlError as err:
            print(f"{season}:{episode}  no transcript: {err}")
            continue
        if current:
            cues = [cue for cue in cues if cue[0] <= entry["position_seconds"]]
        text = render(cues)
        path = save(f"{args.id}-s{season:02}e{episode:02}", text)
        until = f", only until {clock(entry['position_seconds'])}" if current else ""
        print(f"{season}:{episode}  {path} ({len(text)} characters{until}; {label})")


def watched(item):
    if item["status"] == "open":
        return ""
    return f"watched {item['watched_at'][:10]}" if item.get("watched_at") else "watched (date unknown)"


def stars(item):
    rating = item.get("rating")
    shown = "★" * (rating // 2) + ("½" if rating % 2 else "") if rating else ""
    return " ".join(filter(None, [shown, "♥" if item.get("liked") else ""]))


def print_item(item):
    year = f" ({item['release_info']})" if item["release_info"] else ""
    facts = ", ".join(filter(None, [item["runtime"], ", ".join(item["genres"][:3]), watched(item), stars(item)]))
    print(f"{item['type']:6}  {item['name']}{year}{'  ' + facts if facts else ''}\n        {item['id']}")
    if item["note"]:
        print(f"        Note: {item['note']}")


def cmd_list(args):
    query = {"status": args.status}
    if args.type:
        query["type"] = args.type
    items = api("GET", f"/watchlist?{urllib.parse.urlencode(query)}")["items"]
    if args.json:
        return items
    for item in items:
        print_item(item)
    if not items:
        print("The watchlist is empty.")


def cmd_add(args):
    title_id = re.sub(r"^(tt\d+)(:\d+)+$", r"\1", args.id)
    kind = args.type
    if re.match(r"tt\d+$|ccc:event:", title_id):
        # Never the caller's word: Cinemeta describes some series as an unrelated film.
        kind = "movie" if title_id.startswith("ccc:") else title_meta(title_id).get("type")
        if args.type and args.type != kind:
            raise CtlError(f"{title_id} is a {kind}, not a {args.type}")
    if kind not in ("movie", "series"):
        raise CtlError("this id needs --type movie or --type series, as search shows it")
    body = {"id": title_id, "type": kind, "note": args.note}
    if args.watched or args.on:
        body.update(status="watched", watched_at=args.on)
    data = api("POST", "/watchlist", body)
    if args.json:
        return data
    print("Added:" if data["added"] else "Was on the list already, and stays as it is:")
    print_item(data["item"])
    if not data["resolved"]:
        print("No add-on knows this id yet. Check that it is right.", file=sys.stderr)


def change(title_id, body):
    data = api("PATCH", f"/watchlist/{quote(title_id)}", body)
    print_item(data["item"])


def cmd_note(args):
    change(args.id, {"note": args.text or None})


def cmd_done(args):
    change(args.id, {"status": "watched"})


def parse_stars(text):
    try:
        rating = float(text.replace(",", ".")) * 2
    except ValueError:
        rating = 0
    if rating not in range(1, 11):
        raise argparse.ArgumentTypeError("0.5 to 5 stars, in halves")
    return int(rating)


def cmd_rate(args):
    if args.stars is None and args.like is None:
        raise CtlError("give the stars, --like or --no-like")
    change(args.id, {**({"rating": args.stars} if args.stars else {}), **({"liked": args.like} if args.like is not None else {})})


def cmd_reopen(args):
    change(args.id, {"status": "open"})


def cmd_move(args):
    change(args.id, {"position": args.position})


def cmd_remove(args):
    api("DELETE", f"/watchlist/{quote(args.id)}")
    print("Removed.")


def cmd_status(args):
    data = api("GET", "/status")
    if args.check:
        # Read by hey-computer (`stremio_status_cmd`). An unreachable watchlist is exit code 1.
        if data["library"] in ("off", "key_expired"):
            sys.exit(2)
        if data.get("installed") is False:
            sys.exit(4)
        sys.exit(0 if data["library"] in ("ok", "starting") else 3)
    if args.json:
        return data
    print(f"Watchlist: reachable. Stremio Library: {data['library']}")
    if data.get("installed") is False:
        print("The add-on is not installed in Stremio.")
    if data.get("pending"):
        print(f"Changes that the Library still has to get: {data['pending']} (see `stremio-ctl sync`)")


def cmd_sync(args):
    data = api("GET", "/sync")
    if args.json:
        return data
    print(f"Stremio Library: {data['library']}, last read: {data['synced_at'] or 'never'}")
    if not data["writes"]:
        print("Writing is switched off: this is only what would change.")
    for key, label in (("add", "Add"), ("remove", "Remove"), ("mark_watched", "Mark as watched")):
        for title in data[key]:
            waits = ", after it has stopped playing" if title["playing"] else ""
            print(f"{label}: {title['name']}  [{title['id']}]{waits}")
    if not (data["add"] or data["remove"] or data["mark_watched"]):
        print("Nothing is waiting: the watchlist and the Library are the same.")


def cmd_install_url(args):
    print(api("GET", "/install")["url"])


def build_parser():
    parser = argparse.ArgumentParser(prog="stremio-ctl", description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)

    def command(name, function, summary, json_output=False):
        sub = commands.add_parser(name, help=summary, description=summary)
        sub.set_defaults(function=function)
        if json_output:
            sub.add_argument("--json", action="store_true")
        return sub

    def title(sub):
        sub.add_argument("id")
        return sub

    kinds = ["movie", "series"]
    sub = command("search", cmd_search, "search in every add-on that is installed in Stremio", True)
    sub.add_argument("query")
    sub.add_argument("--type", choices=kinds)
    sub.add_argument("--limit", type=int, default=15)
    sub = title(command("info", cmd_info, "describe a title and its episodes", True))
    sub.add_argument("--season", type=int)
    sub.add_argument("--overview", action="store_true", help="with what happens in each episode")
    sub = title(command("subs", cmd_subs, "transcript of a film, an episode or a talk", True))
    sub.add_argument("--episode", type=parse_episode, metavar="S:E")
    sub.add_argument("--lang", action="append", default=[], help="eng, deu, …; repeat it for a second choice")
    sub.add_argument("--from", dest="start", type=parse_clock, default=0.0)
    sub.add_argument("--to", dest="end", type=parse_clock)
    sub.add_argument("--find", metavar="REGEX", help="only the places that match")
    sub.add_argument("--context", type=int, default=3, help="cues around a match")
    sub.add_argument("--pick", type=int, default=0, help="another track in that language")
    sub.add_argument("--tracks", action="store_true", help="only list the languages")
    sub = command("mediathek", cmd_mediathek, "search ARD and ZDF, with subtitle addresses", True)
    sub.add_argument("query")
    sub.add_argument("--channel")
    sub.add_argument("--limit", type=int, default=10)
    sub = command("progress", cmd_progress, "what was played, and up to where", True)
    sub.add_argument("id", nargs="?")
    sub.add_argument("--limit", type=int, default=15)
    sub = title(command("recap", cmd_recap, "transcripts of a series up to the position, and no further"))
    sub.add_argument("--episodes", type=int, default=2, help="episodes before the current one")
    sub.add_argument("--lang", action="append", default=[])
    sub = command("list", cmd_list, "the watchlist", True)
    sub.add_argument("--status", choices=["open", "watched", "all"], default="open")
    sub.add_argument("--type", choices=kinds)
    sub = title(command("add", cmd_add, "add a title to the watchlist", True))
    sub.add_argument("--type", choices=kinds, help="only needed for ids other than tt and ccc:")
    sub.add_argument("--note")
    sub.add_argument("--watched", action="store_true", help="seen already, on an unknown date unless --on tells it")
    sub.add_argument("--on", metavar="YYYY-MM-DD", help="when it was watched")
    sub = title(command("rate", cmd_rate, "his rating of an entry"))
    sub.add_argument("stars", type=parse_stars, nargs="?", help="0.5 to 5")
    sub.add_argument("--like", action=argparse.BooleanOptionalAction)
    sub = title(command("note", cmd_note, "set the note of an entry; an empty one removes it"))
    sub.add_argument("text")
    title(command("done", cmd_done, "mark as watched"))
    title(command("reopen", cmd_reopen, "put back to the titles to watch"))
    sub = title(command("move", cmd_move, "move to the top or bottom"))
    sub.add_argument("position", choices=["top", "bottom"])
    title(command("remove", cmd_remove, "remove from the watchlist"))
    sub = command("status", cmd_status, "whether the watchlist and the Library work", True)
    sub.add_argument("--check", action="store_true", help="print nothing, exit code 0: works, 2: account not connected, 3: sync fails, 4: add-on not installed in Stremio, 1: unreachable")
    command("sync", cmd_sync, "what the Stremio Library still has to get from the watchlist", True)
    command("install-url", cmd_install_url, "the secret address of the add-on")
    return parser


def main(argv=None):
    signal.signal(signal.SIGPIPE, signal.SIG_DFL)
    args = build_parser().parse_args(argv)
    try:
        data = args.function(args)
    except CtlError as err:
        print(f"stremio-ctl: {err}", file=sys.stderr)
        return 1
    if data is not None:
        print(json.dumps(data, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
