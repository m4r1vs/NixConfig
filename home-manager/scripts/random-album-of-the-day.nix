{
  host,
  lib,
  pkgs,
  scripts,
  ...
}: let
  inherit (host) isDarwin;
  spotifyCtlPath = lib.optionalString (!isDarwin) (toString scripts.spotify-ctl);
  openBin =
    if isDarwin
    then "/usr/bin/open"
    else "${pkgs.xdg-utils}/bin/xdg-open";
in {
  random-album-of-the-day =
    pkgs.writers.writePython3 "random-album-of-the-day" {
      flakeIgnore = ["E501" "W503"];
    } ''
      import argparse
      import datetime as dt
      import html
      from html.parser import HTMLParser
      import json
      import os
      import random
      import re
      import subprocess
      import sys
      import tempfile
      import urllib.error
      import urllib.parse
      import urllib.request
      from zoneinfo import ZoneInfo

      TZ = ZoneInfo(os.environ.get("AOTD_TZ", "Europe/Berlin"))
      BASE_URL = "https://daily.bandcamp.com"
      LISTING_URL = f"{BASE_URL}/album-of-the-day"
      UA = "Mozilla/5.0 (compatible; HeyComputer/1.0; BandcampAOTD)"
      SPOTIFY_PLAYER_BIN = os.environ.get("SPOTIFY_PLAYER_BIN", "${pkgs.spotify-player}/bin/spotify_player")
      SPOTIFY_CTL_BIN = os.environ.get("SPOTIFY_CTL_BIN", "${spotifyCtlPath}")
      NOTIFY_BIN = os.environ.get("NOTIFY_BIN", "${scripts.nixos-notify}")
      NOTIFY_ICON = "nix-mascot-with-headphones"
      OPEN_BIN = "${openBin}"
      IS_DARWIN = ${
        if isDarwin
        then "True"
        else "False"
      }
      DEFAULT_STATE_FILE = os.path.join(
          os.environ.get("XDG_STATE_HOME", os.path.expanduser("~/.local/state")),
          "hey-computer",
          "proactive",
          "album-of-the-day.json",
      )
      STATE_FILE = os.environ.get("AOTD_STATE_FILE", DEFAULT_STATE_FILE)
      MAX_SEEN = 400
      MAX_PAGES = 20

      TITLE_RE = re.compile(
          r'<a\s+class="title"\s+href="(/album-of-the-day/[^"?#]+)"[^>]*>(.*?)</a>',
          re.IGNORECASE | re.DOTALL,
      )


      class ArticleMetaParser(HTMLParser):
          def __init__(self):
              super().__init__()
              self.meta = {}
              self.player_infos = []
              self.ld_json_blocks = []
              self._in_ld_json = False
              self._ld_buf = []

          def handle_starttag(self, tag, attrs):
              low_tag = tag.lower()
              attr_map = {k.lower(): (v or "") for k, v in attrs}
              if "data-player-infos" in attr_map and attr_map["data-player-infos"].strip():
                  self.player_infos.append(attr_map["data-player-infos"])
              if low_tag == "meta":
                  key = (attr_map.get("property") or attr_map.get("name") or "").strip().lower()
                  content = attr_map.get("content") or ""
                  if key and content and key not in self.meta:
                      self.meta[key] = content
              elif low_tag == "script" and attr_map.get("type", "").strip().lower() == "application/ld+json":
                  self._in_ld_json = True
                  self._ld_buf = []

          def handle_data(self, data):
              if self._in_ld_json:
                  self._ld_buf.append(data)

          def handle_endtag(self, tag):
              if tag.lower() == "script" and self._in_ld_json:
                  raw = "".join(self._ld_buf).strip()
                  if raw:
                      self.ld_json_blocks.append(raw)
                  self._in_ld_json = False
                  self._ld_buf = []


      def clean_text(s):
          if not s:
              return ""
          text = re.sub(r"<[^>]+>", " ", s)
          text = html.unescape(text)
          return re.sub(r"\s+", " ", text).strip()


      def http_get(url, timeout=8):
          req = urllib.request.Request(url, headers={"User-Agent": UA})
          with urllib.request.urlopen(req, timeout=timeout) as resp:
              raw = resp.read(2 * 1024 * 1024)
              charset = resp.headers.get_content_charset() or "utf-8"
              return raw.decode(charset, errors="replace")


      def notify(summary, body="", urgency=None, actions=None, timeout_ms=None):
          if os.environ.get("AOTD_NO_NOTIFY") == "1" or not NOTIFY_BIN or not os.path.exists(NOTIFY_BIN):
              return ""
          cmd = [NOTIFY_BIN, "-n", NOTIFY_ICON, "-h", "string:synchronous:random-album", "-e"]
          if urgency:
              cmd.extend(["-u", urgency])
          if timeout_ms:
              cmd.extend(["-t", str(timeout_ms)])
          for act in (actions or []):
              cmd.extend(["--action", act])
          cmd.append(summary)
          if body:
              cmd.append(body)
          try:
              res = subprocess.run(cmd, capture_output=True, text=True, timeout=15)
              return res.stdout.strip()
          except Exception:
              return ""


      def load_state():
          if os.path.exists(STATE_FILE):
              try:
                  with open(STATE_FILE, "r", encoding="utf-8") as f:
                      data = json.load(f)
                  if isinstance(data, dict):
                      data.setdefault("version", 1)
                      data.setdefault("seen", [])
                      return data
              except Exception:
                  pass
          return {"version": 1, "current": None, "seen": []}


      def save_state(state):
          parent = os.path.dirname(os.path.abspath(STATE_FILE))
          os.makedirs(parent, mode=0o700, exist_ok=True)
          seen = state.get("seen") or []
          if len(seen) > MAX_SEEN:
              state["seen"] = seen[-MAX_SEEN:]
          fd, tmp_path = tempfile.mkstemp(prefix=".aotd.", dir=parent)
          try:
              with os.fdopen(fd, "w", encoding="utf-8") as f:
                  json.dump(state, f, ensure_ascii=False, indent=2)
                  f.write("\n")
                  f.flush()
                  os.fsync(f.fileno())
              os.chmod(tmp_path, 0o600)
              os.replace(tmp_path, STATE_FILE)
          except Exception:
              if os.path.exists(tmp_path):
                  os.unlink(tmp_path)
              raise


      def parse_listing_page(page_num=1):
          url = LISTING_URL if page_num <= 1 else f"{LISTING_URL}?page={page_num}"
          body = http_get(url, timeout=8)
          entries = []
          seen_paths = set()
          for m in TITLE_RE.finditer(body):
              path = m.group(1).strip()
              raw_title = clean_text(m.group(2))
              if path and raw_title and path not in seen_paths:
                  seen_paths.add(path)
                  entries.append((path, raw_title))
          return entries


      def split_listing_title(raw_title):
          cleaned = clean_text(raw_title)
          if "," in cleaned:
              artist_part, rest = cleaned.split(",", 1)
              artist = artist_part.strip()
              album = rest.strip()
              m_quoted = re.search(r'[“"]([^”"]+)[”"]', album)
              if m_quoted:
                  album = m_quoted.group(1).strip()
              else:
                  album = album.strip('“”"\' ')
              if artist and album:
                  return artist, album
          return "Bandcamp Artist", cleaned.strip('“”"\' ')


      def clean_genre(val):
          s = clean_text(str(val or ""))
          if not s:
              return ""
          if s.startswith(("http://", "https://")):
              s = urllib.parse.urlsplit(s).path.rstrip("/").rsplit("/", 1)[-1]
              s = s.replace("-", " ").title()
          return s


      def hydrate_article(path, raw_title, pick_date):
          review_url = f"{BASE_URL}{path}"
          fallback_artist, fallback_album = split_listing_title(raw_title)
          artist = fallback_artist
          album = fallback_album
          location = ""
          bandcamp_url = ""
          art_url = ""
          pitch = ""
          published = ""
          genre = ""

          try:
              doc = http_get(review_url, timeout=8)
              parser = ArticleMetaParser()
              parser.feed(doc)
              for raw_pi in parser.player_infos:
                  try:
                      infos = json.loads(html.unescape(raw_pi))
                      if isinstance(infos, list) and infos:
                          first = infos[0] or {}
                          artist = clean_text(first.get("band_name")) or artist
                          album = clean_text(first.get("title")) or album
                          location = clean_text(first.get("band_location"))
                          tralbum_url = (first.get("tralbum_url") or "").strip()
                          if tralbum_url.startswith(("https://", "http://")):
                              bandcamp_url = tralbum_url
                          art_id = first.get("art_id")
                          if art_id:
                              art_url = f"https://f4.bcbits.com/img/a{art_id}_16.jpg"
                          break
                  except Exception:
                      continue

              pitch = clean_text(parser.meta.get("og:description", ""))
              if not art_url:
                  og_img = (parser.meta.get("og:image") or "").strip()
                  if og_img.startswith(("https://", "http://")):
                      art_url = og_img
              pub_raw = (parser.meta.get("article:published_time") or "").strip()
              if pub_raw:
                  published = pub_raw[:10]

              for raw_ld in parser.ld_json_blocks:
                  try:
                      ld = json.loads(raw_ld)
                      if isinstance(ld, dict):
                          g = ld.get("genre")
                          if isinstance(g, list) and g:
                              parts = [clean_genre(x) for x in g[:2]]
                              genre = ", ".join(p for p in parts if p)
                          elif isinstance(g, str) and g.strip():
                              genre = clean_genre(g)
                          if genre:
                              break
                  except Exception:
                      continue
          except Exception:
              pass

          sp = match_spotify(artist, album)
          return {
              "date": pick_date,
              "path": path,
              "artist": artist,
              "album": album,
              "genre": genre,
              "location": location,
              "published": published or pick_date,
              "pitch": pitch,
              "review_url": review_url,
              "bandcamp_url": bandcamp_url or review_url,
              "art_url": art_url,
              "spotify_status": sp["spotify_status"],
              "spotify_id": sp["spotify_id"],
              "spotify_url": sp["spotify_url"],
          }


      def normalize_match_str(s):
          text = (s or "").replace("’", "'").replace("‘", "'").replace("“", '"').replace("”", '"').replace("–", "-").replace("—", "-")
          text = text.replace("&", " and ")
          text = re.sub(r"[^0-9a-zA-Z\s]", " ", text.casefold())
          return [tok for tok in text.split() if tok]


      def normalize_query_text(s):
          text = (s or "").replace("’", "'").replace("‘", "'").replace("–", "-").replace("—", "-")
          text = text.replace('"', "")
          return re.sub(r"\s+", " ", text).strip()


      def run_spotify_search(query):
          res = subprocess.run(
              [SPOTIFY_PLAYER_BIN, "search", query],
              capture_output=True,
              text=True,
              timeout=8,
          )
          if res.returncode != 0 or not res.stdout.strip():
              return []
          try:
              data = json.loads(res.stdout)
              return data.get("albums") or []
          except Exception:
              return []


      def album_candidate_matches(cand, norm_artist, norm_album):
          cand_name = cand.get("name") or ""
          cand_artists = " ".join((a.get("name") or "") for a in (cand.get("artists") or []))
          c_alb_tokens = set(normalize_match_str(cand_name))
          q_alb_tokens = set(norm_album)
          if not c_alb_tokens or not q_alb_tokens:
              return False
          overlap_alb = len(c_alb_tokens & q_alb_tokens) / max(len(q_alb_tokens), 1)
          if overlap_alb < 0.65:
              return False
          if not norm_artist or norm_artist == ["various", "artists"]:
              return True
          c_art_tokens = set(normalize_match_str(cand_artists))
          q_art_tokens = set(norm_artist)
          return bool(c_art_tokens & q_art_tokens)


      def match_spotify(artist, album):
          if os.environ.get("AOTD_SKIP_SPOTIFY") == "1" or not SPOTIFY_PLAYER_BIN or not os.path.exists(SPOTIFY_PLAYER_BIN):
              return {"spotify_status": "unavailable", "spotify_id": "", "spotify_url": ""}

          q_art = normalize_query_text(artist)
          q_alb = normalize_query_text(album)
          norm_art = normalize_match_str(artist)
          norm_alb = normalize_match_str(album)

          if q_art.lower() == "various artists" or not q_art:
              pass1_query = f'album:"{q_alb}"'
          else:
              pass1_query = f'album:"{q_alb}" artist:"{q_art}"'

          albums = run_spotify_search(pass1_query)
          for cand in albums:
              if cand.get("id") and album_candidate_matches(cand, norm_art, norm_alb):
                  aid = str(cand["id"])
                  return {
                      "spotify_status": "matched",
                      "spotify_id": aid,
                      "spotify_url": f"https://open.spotify.com/album/{aid}",
                  }

          clean_alb_fallback = re.sub(r"\s*\([^)]*(deluxe|edition|reissue|remaster)[^)]*\)\s*$", "", q_alb, flags=re.IGNORECASE).strip()
          pass2_query = f"{q_art} {clean_alb_fallback}".strip() if q_art.lower() != "various artists" else clean_alb_fallback
          for cand in run_spotify_search(pass2_query):
              if cand.get("id") and album_candidate_matches(cand, norm_art, normalize_match_str(clean_alb_fallback)):
                  aid = str(cand["id"])
                  return {
                      "spotify_status": "matched",
                      "spotify_id": aid,
                      "spotify_url": f"https://open.spotify.com/album/{aid}",
                  }

          return {"spotify_status": "unavailable", "spotify_id": "", "spotify_url": ""}


      def choose_candidate(state, strategy, exclude_paths=None):
          seen_set = {e.get("path") for e in (state.get("seen") or []) if isinstance(e, dict) and e.get("path")}
          if exclude_paths:
              seen_set |= set(exclude_paths)

          if strategy == "newest":
              for page in range(1, MAX_PAGES + 1):
                  entries = parse_listing_page(page)
                  if not entries:
                      break
                  unseen = [e for e in entries if e[0] not in seen_set]
                  if unseen:
                      return unseen[0], False
          else:
              pool = []
              for page in range(1, 4):
                  entries = parse_listing_page(page)
                  pool.extend(e for e in entries if e[0] not in seen_set)
                  if page >= 3 and pool:
                      break
              if not pool:
                  for page in range(4, MAX_PAGES + 1):
                      entries = parse_listing_page(page)
                      if not entries:
                          break
                      pool = [e for e in entries if e[0] not in seen_set]
                      if pool:
                          break
              if pool:
                  return random.choice(pool), False

          entries_p1 = parse_listing_page(1)
          if not entries_p1:
              raise RuntimeError("No Album of the Day entries parsed from Bandcamp Daily")
          if strategy == "newest":
              return entries_p1[0], True
          return random.choice(entries_p1), True


      def pick_and_save(target_date, strategy, source, exclude_paths=None):
          state = load_state()
          (path, raw_title), wrapped = choose_candidate(state, strategy, exclude_paths=exclude_paths)
          if wrapped:
              state["seen"] = []
          album_rec = hydrate_article(path, raw_title, target_date)
          state["current"] = album_rec
          seen = state.get("seen") or []
          if not any(isinstance(e, dict) and e.get("path") == path for e in seen):
              seen.append({"path": path, "picked_on": target_date, "source": source})
          state["seen"] = seen
          save_state(state)
          return album_rec


      def start_spotify_album(spotify_id):
          if SPOTIFY_CTL_BIN and os.path.exists(SPOTIFY_CTL_BIN):
              ens = subprocess.run([SPOTIFY_CTL_BIN, "ensure-device"], capture_output=True, text=True, timeout=14)
              if ens.returncode != 0:
                  detail = (ens.stderr or ens.stdout or "").strip()
                  raise RuntimeError(detail or "No active Spotify Connect device available")
          res = subprocess.run(
              [SPOTIFY_PLAYER_BIN, "playback", "start", "context", "--id", spotify_id, "album"],
              capture_output=True,
              text=True,
              timeout=10,
          )
          if res.returncode != 0:
              detail = (res.stderr or res.stdout or "").strip()
              raise RuntimeError(detail or f"spotify_player failed starting album {spotify_id}")


      def emit_record(rec, fmt_json=False, fmt_kv=False):
          if fmt_json:
              print(json.dumps(rec, ensure_ascii=False, indent=2))
          elif fmt_kv:
              def kv(k, v):
                  clean = re.sub(r"[\r\n]+", " ", str(v or "")).strip()
                  print(f"{k}: {clean}")

              kv("album_status", "ok")
              kv("album_date", rec.get("date"))
              kv("album_artist", rec.get("artist"))
              kv("album_title", rec.get("album"))
              kv("album_genre", rec.get("genre"))
              kv("album_location", rec.get("location"))
              kv("album_published", rec.get("published"))
              kv("album_pitch", rec.get("pitch"))
              kv("album_review_url", rec.get("review_url"))
              kv("album_bandcamp_url", rec.get("bandcamp_url"))
              kv("album_art_url", rec.get("art_url"))
              kv("album_spotify_status", rec.get("spotify_status"))
              kv("album_spotify_id", rec.get("spotify_id"))
              kv("album_spotify_url", rec.get("spotify_url"))
          else:
              print(f"{rec.get('artist')} — {rec.get('album')} ({rec.get('bandcamp_url')})")


      def cmd_pick(args):
          target_date = args.date or dt.datetime.now(TZ).date().isoformat()
          state = load_state()
          cur = state.get("current")
          if isinstance(cur, dict) and cur.get("date") == target_date and cur.get("artist") and cur.get("album"):
              emit_record(cur, fmt_json=args.json, fmt_kv=args.kv)
              return 0
          d = dt.date.fromisoformat(target_date)
          strategy = "newest" if d.weekday() < 5 else "random"
          rec = pick_and_save(target_date, strategy, "morning_brief")
          emit_record(rec, fmt_json=args.json, fmt_kv=args.kv)
          return 0


      def cmd_spin(args):
          target_date = args.date or dt.datetime.now(TZ).date().isoformat()
          rec = pick_and_save(target_date, "random", "spin")
          if args.play and rec.get("spotify_id"):
              start_spotify_album(rec["spotify_id"])
          emit_record(rec, fmt_json=args.json, fmt_kv=args.kv)
          return 0


      def cmd_current(args):
          state = load_state()
          cur = state.get("current")
          if not isinstance(cur, dict) or not cur.get("artist"):
              if args.kv:
                  print("album_status: unavailable")
                  return 0
              print("No current Album of the Day stored.", file=sys.stderr)
              return 1
          emit_record(cur, fmt_json=args.json, fmt_kv=args.kv)
          return 0


      def cmd_play(args):
          spotify_id = (args.play_id or "").strip()
          label = "Album of the Day"
          if not spotify_id:
              state = load_state()
              cur = state.get("current") or {}
              spotify_id = (cur.get("spotify_id") or "").strip()
              if cur.get("artist") and cur.get("album"):
                  label = f"{cur['artist']} — {cur['album']}"
              if not spotify_id:
                  raise RuntimeError("Current Album of the Day is Bandcamp-only or missing Spotify ID")
          start_spotify_album(spotify_id)
          msg = f"Playing {label} on Spotify"
          if args.json:
              print(json.dumps({"status": "playing", "spotify_id": spotify_id, "message": msg}, ensure_ascii=False))
          else:
              print(msg)
          return 0


      def cmd_default():
          today = dt.datetime.now(TZ).date().isoformat()
          notify("Connecting to Bandcamp...", "Picking a random Album of the Day", urgency="low")
          tried = set()
          rec = None
          try:
              for _ in range(3):
                  cand = pick_and_save(today, "random", "hotkey", exclude_paths=tried)
                  rec = cand
                  tried.add(cand["path"])
                  if cand.get("spotify_status") == "matched" and cand.get("spotify_id"):
                      break
          except Exception as exc:
              notify("Failed to reach Bandcamp", str(exc))
              return 0

          if not rec:
              notify("Failed to query Bandcamp", "No album found")
              return 0

          title_line = f"{rec['artist']}, “{rec['album']}”"
          open_target = rec.get("bandcamp_url") or rec.get("review_url")

          if not rec.get("spotify_id"):
              resp = notify("Bandcamp-only Album of the Day:", title_line, urgency="low", actions=["open=Open on Bandcamp"])
              if "open" in resp and open_target:
                  subprocess.Popen([OPEN_BIN, open_target], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
              return 0

          try:
              start_spotify_album(rec["spotify_id"])
          except Exception as exc:
              notify(f"Failed to start playback of \"{title_line}\"", str(exc))
              return 0

          if IS_DARWIN:
              if open_target:
                  subprocess.Popen([OPEN_BIN, open_target], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
              return 0

          resp = notify("Playing a random Album of the Day:", title_line, urgency="low", actions=["open=Open on Bandcamp"])
          if "open" in resp and open_target:
              subprocess.Popen([OPEN_BIN, open_target], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
          return 0


      def build_parser():
          p = argparse.ArgumentParser(prog="random-album-of-the-day", description="Shared Bandcamp Album of the Day picker and Spotify player.")
          p.add_argument("--pick", action="store_true", help="Pick (idempotent per date) without starting playback.")
          p.add_argument("--spin", action="store_true", help="Pick a fresh random unseen album.")
          p.add_argument("--current", action="store_true", help="Print the stored current album.")
          p.add_argument("--play-current", action="store_true", help="Start Spotify playback for the current album.")
          p.add_argument("--play-id", help="Start Spotify playback for a specific Spotify album ID.")
          p.add_argument("--play", action="store_true", help="With --spin, also start Spotify playback.")
          p.add_argument("--date", help="Override target YYYY-MM-DD date.")
          p.add_argument("--json", action="store_true", help="Output JSON.")
          p.add_argument("--kv", action="store_true", help="Output collector key-value block.")
          return p


      def main():
          args = build_parser().parse_args()
          try:
              if args.play_current or args.play_id:
                  sys.exit(cmd_play(args))
              if args.pick:
                  sys.exit(cmd_pick(args))
              if args.spin:
                  sys.exit(cmd_spin(args))
              if args.current:
                  sys.exit(cmd_current(args))
              sys.exit(cmd_default())
          except Exception as exc:
              if args.kv:
                  print("album_status: unavailable")
                  sys.exit(0)
              if args.json:
                  print(json.dumps({"status": "error", "message": str(exc)}, ensure_ascii=False))
              else:
                  print(f"error: {exc}", file=sys.stderr)
              sys.exit(1)


      if __name__ == "__main__":
          main()
    '';
}
