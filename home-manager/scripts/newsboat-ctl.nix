{pkgs, ...}: {
  newsboat-ctl =
    pkgs.writers.writePython3 "newsboat-ctl" {
      flakeIgnore = ["E501" "W503"];
    } ''
      import argparse
      import datetime as dt
      import html
      from html.parser import HTMLParser
      import json
      import os
      import re
      import shutil
      import signal
      import sqlite3
      import subprocess
      import sys
      import tempfile
      import urllib.error
      import urllib.parse
      import urllib.request
      import xml.etree.ElementTree as ET
      from zoneinfo import ZoneInfo

      signal.signal(signal.SIGPIPE, signal.SIG_DFL)

      TZ = ZoneInfo(os.environ.get("NEWSBOAT_TZ", "Europe/Berlin"))
      NEWSBOAT_BIN = os.environ.get("NEWSBOAT_BIN", "${pkgs.newsboat}/bin/newsboat")
      XDG_CONFIG_HOME = os.environ.get("XDG_CONFIG_HOME", os.path.expanduser("~/.config"))
      XDG_DATA_HOME = os.environ.get("XDG_DATA_HOME", os.path.expanduser("~/.local/share"))
      DEFAULT_URLS = os.path.join(XDG_CONFIG_HOME, "newsboat", "urls")
      DEFAULT_CACHE = os.path.join(XDG_DATA_HOME, "newsboat", "cache.db")
      DEFAULT_CONFIG = os.path.join(XDG_CONFIG_HOME, "newsboat", "config")

      UA = "newsboat-ctl/0.1 (NixOS personal assistant)"
      YT_COOKIE = "SOCS=CAESEwgDEgk0ODE3Nzk3MjQaAmVuIAEaBgiA_LyaBg"
      TIMEOUT = 15


      def get_paths():
          urls = os.environ.get(
              "NEWSBOAT_URLS_FILE",
              os.path.join(XDG_CONFIG_HOME, "newsboat", "urls") if "XDG_CONFIG_HOME" in os.environ else DEFAULT_URLS,
          )
          cache = os.environ.get(
              "NEWSBOAT_CACHE_FILE",
              os.path.join(XDG_DATA_HOME, "newsboat", "cache.db") if "XDG_DATA_HOME" in os.environ else DEFAULT_CACHE,
          )
          cfg = os.environ.get(
              "NEWSBOAT_CONFIG_FILE",
              os.path.join(XDG_CONFIG_HOME, "newsboat", "config") if "XDG_CONFIG_HOME" in os.environ else DEFAULT_CONFIG,
          )
          return urls, cache, cfg


      def is_youtube_url(url):
          if not url:
              return False
          u = url.lower()
          return any(
              h in u
              for h in (
                  "youtube.com/watch",
                  "youtu.be/",
                  "youtube.com/shorts/",
                  "youtube.com/feeds/videos.xml",
                  "youtube.com/@",
                  "youtube.com/channel/",
                  "youtube.com/c/",
                  "youtube.com/user/",
              )
          )


      def is_youtube_short_url(url):
          return bool(url) and "youtube.com/shorts/" in url.lower()


      def tokenize_urls_line(line):
          """Parse a Newsboat urls line with double-quote-only escaping (single quotes are literal)."""
          tokens = []
          i = 0
          n = len(line)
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
                      if ch == "\\" and i + 1 < n:
                          nxt = line[i + 1]
                          if nxt in ('"', "\\"):
                              buf.append(nxt)
                              i += 2
                              continue
                      if ch == '"':
                          i += 1
                          break
                      buf.append(ch)
                      i += 1
                  tokens.append(("".join(buf), True))
              else:
                  start = i
                  while i < n and line[i] not in (" ", "\t"):
                      i += 1
                  tokens.append((line[start:i], False))
          return tokens


      def format_token(val, force_quote=False):
          needs_quote = force_quote or val == "" or any(c in val for c in (" ", "\t", '"', "\\", "#"))
          if not needs_quote:
              return val
          escaped = val.replace("\\", "\\\\").replace('"', '\\"')
          return f'"{escaped}"'


      def format_feed_line(url, title=None, tags=None):
          parts = [format_token(url, force_quote=False)]
          if title:
              parts.append(format_token(f"~{title}", force_quote=True))
          for tag in (tags or []):
              if tag:
                  parts.append(format_token(tag, force_quote=False))
          return " ".join(parts)


      def parse_urls_file(urls_path):
          records = []
          if not os.path.exists(urls_path):
              return records
          with open(urls_path, "r", encoding="utf-8") as f:
              for raw_line in f.read().splitlines():
                  stripped = raw_line.strip()
                  if not stripped or stripped.startswith("#"):
                      records.append({"kind": "raw", "line": raw_line})
                      continue
                  tokens = tokenize_urls_line(raw_line)
                  if not tokens:
                      records.append({"kind": "raw", "line": raw_line})
                      continue
                  first = tokens[0][0]
                  if first.startswith("query:"):
                      records.append({"kind": "query", "line": raw_line, "spec": first, "tokens": [t[0] for t in tokens]})
                      continue
                  title = None
                  tags = []
                  for tok, _quoted in tokens[1:]:
                      if tok.startswith("~") and title is None:
                          title = tok[1:]
                      else:
                          tags.append(tok)
                  records.append({
                      "kind": "feed",
                      "url": first,
                      "title": title,
                      "tags": tags,
                      "line": raw_line,
                  })
          return records


      def write_urls_atomic(urls_path, records):
          if os.path.islink(urls_path):
              target = os.path.realpath(urls_path)
              if target.startswith("/nix/store/"):
                  raise RuntimeError(f"Refusing to mutate read-only Nix store symlink: {urls_path} -> {target}")
          parent = os.path.dirname(os.path.abspath(urls_path))
          os.makedirs(parent, mode=0o755, exist_ok=True)
          content = "\n".join(r["line"] if r["kind"] != "feed" else format_feed_line(r["url"], r["title"], r["tags"]) for r in records)
          if records:
              content += "\n"
          fd, tmp_path = tempfile.mkstemp(prefix=".urls.", dir=parent)
          try:
              with os.fdopen(fd, "w", encoding="utf-8") as f:
                  f.write(content)
                  f.flush()
                  os.fsync(f.fileno())
              os.chmod(tmp_path, 0o644)
              os.replace(tmp_path, urls_path)
          except Exception:
              if os.path.exists(tmp_path):
                  os.unlink(tmp_path)
              raise


      def normalize_url_key(url):
          parsed = urllib.parse.urlsplit(url.strip())
          scheme = parsed.scheme.lower()
          netloc = parsed.netloc.lower()
          path = parsed.path or ""
          if path != "/" and path.endswith("/"):
              path = path.rstrip("/")
          return urllib.parse.urlunsplit((scheme, netloc, path, parsed.query, ""))


      def http_get(url, extra_headers=None, timeout=TIMEOUT):
          headers = {
              "User-Agent": UA,
              "Accept": "application/rss+xml, application/atom+xml, application/xml, text/xml, text/html;q=0.9, */*;q=0.8",
          }
          if extra_headers:
              headers.update(extra_headers)
          req = urllib.request.Request(url, headers=headers)
          with urllib.request.urlopen(req, timeout=timeout) as resp:
              raw = resp.read(2 * 1024 * 1024)
              ctype = (resp.headers.get("Content-Type") or "").lower()
              final_url = resp.geturl()
              charset = resp.headers.get_content_charset() or "utf-8"
              text = raw.decode(charset, errors="replace")
              return final_url, ctype, text


      class AlternateLinkParser(HTMLParser):
          def __init__(self):
              super().__init__()
              self.links = []

          def handle_starttag(self, tag, attrs):
              if tag.lower() != "link":
                  return
              attr_map = {k.lower(): (v or "") for k, v in attrs}
              rels = [r.lower() for r in attr_map.get("rel", "").split()]
              ltype = attr_map.get("type", "").lower().split(";")[0].strip()
              href = attr_map.get("href", "").strip()
              if "alternate" in rels and href and ltype in (
                  "application/rss+xml",
                  "application/atom+xml",
                  "application/xml",
                  "text/xml",
              ):
                  self.links.append((href, ltype, attr_map.get("title", "").strip()))


      def parse_feed_xml(text):
          cleaned = text.lstrip("\ufeff \t\r\n")
          if not cleaned.startswith("<"):
              return None
          try:
              root = ET.fromstring(cleaned)
          except ET.ParseError:
              return None
          tag = root.tag.split("}")[-1].lower()
          if tag == "rss":
              ch = root.find("channel")
              title_el = ch.find("title") if ch is not None else None
              return (title_el.text or "").strip() if title_el is not None and title_el.text else ""
          if tag == "feed":
              for child in root:
                  if child.tag.split("}")[-1].lower() == "title":
                      return (child.text or "").strip()
              return ""
          if tag == "rdf":
              for child in root:
                  if child.tag.split("}")[-1].lower() == "channel":
                      for sub in child:
                          if sub.tag.split("}")[-1].lower() == "title":
                              return (sub.text or "").strip()
              return ""
          return None


      def resolve_youtube_feed(raw_input):
          s = raw_input.strip()
          if s.startswith("@"):
              s = f"https://www.youtube.com/{s}"
          elif not re.match(r"^[a-zA-Z][a-zA-Z0-9+.-]*://", s):
              if s.startswith(("youtube.com/", "www.youtube.com/", "m.youtube.com/", "youtu.be/")):
                  s = "https://" + s
              else:
                  return None

          parsed = urllib.parse.urlsplit(s)
          host = parsed.netloc.lower()
          if not any(h == host or host.endswith("." + h) for h in ("youtube.com", "youtu.be")):
              return None

          if parsed.path.startswith("/feeds/videos.xml"):
              return s, None

          m_chan = re.match(r"^/channel/(UC[\w-]+)", parsed.path)
          if m_chan:
              return f"https://www.youtube.com/feeds/videos.xml?channel_id={m_chan.group(1)}", None

          qs = urllib.parse.parse_qs(parsed.query)
          if "list" in qs and qs["list"]:
              return f"https://www.youtube.com/feeds/videos.xml?playlist_id={qs['list'][0]}", None

          try:
              final_url, _ctype, body = http_get(s, extra_headers={"Cookie": YT_COOKIE})
              parser = AlternateLinkParser()
              parser.feed(body)
              for href, _ltype, ltitle in parser.links:
                  abs_href = urllib.parse.urljoin(final_url, href)
                  if "youtube.com/feeds/videos.xml" in abs_href:
                      return abs_href, (ltitle or None)
              for pat in (
                  r'itemprop="channelId"\s+content="(UC[\w-]+)"',
                  r'"externalId"\s*:\s*"(UC[\w-]+)"',
                  r'"channelId"\s*:\s*"(UC[\w-]+)"',
                  r'channel_id=(UC[\w-]+)',
              ):
                  m = re.search(pat, body)
                  if m:
                      title_m = re.search(r'<meta property="og:title" content="([^"]+)"', body)
                      ch_title = html.unescape(title_m.group(1)).strip() if title_m else None
                      if parsed.path.startswith(("/watch", "/shorts")) or host == "youtu.be":
                          ch_title = None
                      return f"https://www.youtube.com/feeds/videos.xml?channel_id={m.group(1)}", ch_title
          except Exception:
              pass

          yt_dlp = shutil.which("yt-dlp")
          if yt_dlp:
              try:
                  res = subprocess.run(
                      [yt_dlp, "--dump-single-json", "--playlist-items", "0", "--no-warnings", s],
                      capture_output=True,
                      text=True,
                      timeout=20,
                  )
                  if res.returncode == 0 and res.stdout.strip():
                      meta = json.loads(res.stdout)
                      cid = meta.get("channel_id")
                      cname = meta.get("channel") or meta.get("uploader")
                      if cid:
                          return f"https://www.youtube.com/feeds/videos.xml?channel_id={cid}", cname
              except Exception:
                  pass
          raise RuntimeError(f"Could not resolve YouTube RSS feed from: {raw_input}")


      def resolve_feed_candidate(raw_input, verify=True):
          yt = resolve_youtube_feed(raw_input)
          is_yt = yt is not None
          yt_title_hint = None
          if yt is not None:
              candidate_url, yt_title_hint = yt
          else:
              candidate_url = raw_input.strip()
              if not re.match(r"^[a-zA-Z][a-zA-Z0-9+.-]*://", candidate_url):
                  candidate_url = "https://" + candidate_url

          if not verify:
              return candidate_url, yt_title_hint, is_yt

          final_url, _ctype, body = http_get(candidate_url)
          xml_title = parse_feed_xml(body)
          if xml_title is not None:
              return final_url, (xml_title or yt_title_hint), (is_yt or is_youtube_url(final_url))

          parser = AlternateLinkParser()
          parser.feed(body)
          if not parser.links:
              raise RuntimeError(f"No RSS/Atom feed found at {candidate_url}")

          def rank_link(item):
              href, ltype, _title = item
              low = href.lower()
              score = 0
              if "comments" in low:
                  score += 10
              if ltype == "application/atom+xml":
                  score += 1
              return score

          best_href, _best_type, best_title = sorted(parser.links, key=rank_link)[0]
          feed_url = urllib.parse.urljoin(final_url, best_href)
          feed_final, _f_ctype, feed_body = http_get(feed_url)
          feed_xml_title = parse_feed_xml(feed_body)
          if feed_xml_title is None:
              raise RuntimeError(f"Discovered link is not valid RSS/Atom XML: {feed_final}")
          return feed_final, (feed_xml_title or best_title or None), is_youtube_url(feed_final)


      def check_cache_lock(cache_path):
          lock_path = f"{cache_path}.lock"
          if not os.path.exists(lock_path):
              return False, None
          try:
              with open(lock_path, "r", encoding="utf-8") as f:
                  pid_str = f.read().strip()
              pid = int(pid_str)
          except Exception:
              return False, None
          try:
              os.kill(pid, 0)
          except ProcessLookupError:
              return False, None
          except PermissionError:
              pass
          comm_path = f"/proc/{pid}/comm"
          if os.path.exists(comm_path):
              try:
                  with open(comm_path, "r", encoding="utf-8") as f:
                      comm = f.read().strip().lower()
                  if "newsboat" not in comm:
                      return False, None
              except Exception:
                  pass
          return True, pid


      def open_cache_ro(cache_path):
          if not os.path.exists(cache_path):
              return None
          uri = f"file:{urllib.parse.quote(os.path.abspath(cache_path))}?mode=ro"
          conn = sqlite3.connect(uri, uri=True, timeout=5.0)
          conn.row_factory = sqlite3.Row
          return conn


      def format_ts(epoch):
          if not epoch:
              return ""
          return dt.datetime.fromtimestamp(int(epoch), tz=TZ).strftime("%Y-%m-%d %H:%M")


      YT_BOILERPLATE_RE = re.compile(
          r"^(={3,}|-{4,}|(subscribe|patreon|merch|twitter|instagram|tiktok|facebook|twitch|discord|follow|business|check out my|second channel|podcast|official\s+site|tnd\s+twitch|tnd\s+podcast|other\s+reviews|more .+ reviews)\s*[:：]|listen:\s*https?://|https?://(bit\.ly|linktr\.ee)/)",
          re.IGNORECASE,
      )
      YT_SIGNAL_RE = re.compile(
          r"^(fav(ou?rite)?\s+tracks?|least\s+fav(ou?rite)?\s+tracks?|best\s+tracks?|score|rating|\d+(\.\d+)?/10\b|(light|decent|strong)\s+\d+|not\s+good\b|classic\b|\(\d{4}\b)",
          re.IGNORECASE,
      )


      def strip_html(raw_text, max_len=240):
          if not raw_text:
              return ""
          text = re.sub(r"<[^>]+>", " ", raw_text)
          text = html.unescape(text)
          text = re.sub(r"\s+", " ", text).strip()
          if len(text) > max_len:
              return text[: max_len - 1].rstrip() + "…"
          return text


      def clean_youtube_text(raw_text, max_len=360):
          if not raw_text:
              return ""
          text = re.sub(r"<[^>]+>", "\n", raw_text)
          text = html.unescape(text)
          lead = []
          signals = []
          for raw_line in text.splitlines():
              line = re.sub(r"\s+", " ", raw_line).strip()
              if not line:
                  continue
              if YT_SIGNAL_RE.match(line):
                  if line not in signals:
                      signals.append(line)
                  continue
              if YT_BOILERPLATE_RE.match(line):
                  continue
              if len(lead) < 3 and not line.lower().startswith(("http://", "https://")):
                  lead.append(line)
          combined = " | ".join(signals + lead) if signals else " ".join(lead)
          if not combined:
              return strip_html(raw_text, max_len=max_len)
          if len(combined) > max_len:
              return combined[: max_len - 1].rstrip() + "…"
          return combined


      def parse_since(spec):
          if not spec:
              return None
          s = spec.strip().lower()
          m = re.match(r"^(\d+)([hdmw])$", s)
          now = dt.datetime.now(TZ)
          if m:
              qty = int(m.group(1))
              unit = m.group(2)
              if unit == "h":
                  delta = dt.timedelta(hours=qty)
              elif unit == "d":
                  delta = dt.timedelta(days=qty)
              elif unit == "w":
                  delta = dt.timedelta(weeks=qty)
              else:
                  delta = dt.timedelta(minutes=qty)
              return int((now - delta).timestamp())
          try:
              d = dt.date.fromisoformat(spec.strip())
              return int(dt.datetime(d.year, d.month, d.day, 0, 0, tzinfo=TZ).timestamp())
          except ValueError:
              raise RuntimeError(f"Invalid --since specification: {spec} (expected 24h, 7d, or YYYY-MM-DD)")


      def run_reload(urls_path, cache_path, cfg_path, cleanup=False, timeout=60, strict=False):
          records = parse_urls_file(urls_path)
          feeds = [r for r in records if r["kind"] == "feed"]
          if not feeds:
              raise RuntimeError(f"No configured RSS feeds found in {urls_path}")
          locked, pid = check_cache_lock(cache_path)
          if locked:
              payload = {
                  "status": "skipped_locked",
                  "lock_pid": pid,
                  "message": f"Interactive newsboat process (PID {pid}) holds cache lock; skipped reload.",
              }
              return (3 if strict else 0), payload

          os.makedirs(os.path.dirname(os.path.abspath(cache_path)), mode=0o755, exist_ok=True)
          cmd = [NEWSBOAT_BIN, "-u", urls_path, "-c", cache_path]
          if os.path.exists(cfg_path):
              cmd.extend(["-C", cfg_path])
          if cleanup:
              cmd.append("--cleanup")
          cmd.extend(["-x", "reload"])
          proc = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
          if proc.returncode != 0:
              err_msg = (proc.stderr or proc.stdout or "").strip()
              raise RuntimeError(f"newsboat reload failed (exit {proc.returncode}): {err_msg}")

          unread_count = 0
          total_count = 0
          conn = open_cache_ro(cache_path)
          if conn is not None:
              try:
                  row = conn.execute("SELECT SUM(CASE WHEN unread=1 THEN 1 ELSE 0 END) AS u, COUNT(*) AS t FROM rss_item WHERE deleted = 0").fetchone()
                  if row:
                      unread_count = row["u"] or 0
                      total_count = row["t"] or 0
              finally:
                  conn.close()
          return 0, {
              "status": "reloaded",
              "feeds_count": len(feeds),
              "unread_count": unread_count,
              "total_count": total_count,
          }


      def cmd_add(args):
          urls_path, cache_path, cfg_path = get_paths()
          feed_url, detected_title, is_yt = resolve_feed_candidate(args.target, verify=not args.no_verify)
          tags = []
          for t in (args.tag or []) + (args.extra_tags or []):
              t_clean = t.strip()
              if t_clean and t_clean not in tags:
                  tags.append(t_clean)
          if is_yt and "youtube" not in tags:
              tags.append("youtube")

          title = args.title.strip() if args.title else (detected_title or None)
          records = parse_urls_file(urls_path)
          norm_new = normalize_url_key(feed_url)

          status = "added"
          target_record = None
          for rec in records:
              if rec["kind"] == "feed" and normalize_url_key(rec["url"]) == norm_new:
                  target_record = rec
                  break

          changed = False
          if target_record is not None:
              status = "already_present"
              for t in tags:
                  if t not in target_record["tags"]:
                      target_record["tags"].append(t)
                      changed = True
              if args.title and args.title.strip() != target_record["title"]:
                  target_record["title"] = args.title.strip()
                  changed = True
              if changed:
                  status = "updated"
                  write_urls_atomic(urls_path, records)
              title = target_record["title"]
              tags = target_record["tags"]
              feed_url = target_record["url"]
          else:
              records.append({"kind": "feed", "url": feed_url, "title": title, "tags": tags, "line": ""})
              write_urls_atomic(urls_path, records)
              changed = True

          reload_info = None
          if not args.no_reload and (changed or not os.path.exists(cache_path)):
              try:
                  _rc, reload_info = run_reload(urls_path, cache_path, cfg_path)
              except Exception as exc:
                  reload_info = {"status": "error", "message": str(exc)}

          payload = {
              "status": status,
              "url": feed_url,
              "title": title,
              "tags": tags,
              "is_youtube": is_yt,
              "urls_file": urls_path,
              "reload": reload_info,
          }
          if args.json:
              print(json.dumps(payload, ensure_ascii=False, indent=2))
          else:
              label = f'"{title}" ' if title else ""
              tag_str = f" ({', '.join('#' + t for t in tags)})" if tags else ""
              print(f"{status}: {label}{feed_url}{tag_str}")
              if reload_info:
                  print(f"reload: {reload_info.get('status')}")
          return 0


      def cmd_remove(args):
          urls_path, cache_path, cfg_path = get_paths()
          records = parse_urls_file(urls_path)
          feeds = [(idx, r) for idx, r in enumerate(records) if r["kind"] == "feed"]
          if not feeds:
              msg = f"No configured feeds in {urls_path}"
              if args.json:
                  print(json.dumps({"status": "error", "message": msg}))
              else:
                  print(msg, file=sys.stderr)
              return 1

          db_titles = {}
          conn = open_cache_ro(cache_path)
          if conn is not None:
              try:
                  for row in conn.execute("SELECT rssurl, title FROM rss_feed"):
                      if row["title"]:
                          db_titles[row["rssurl"]] = row["title"]
              finally:
                  conn.close()

          needle = args.match.strip()
          needle_low = needle.lower()
          needle_norm = normalize_url_key(needle) if "://" in needle else None

          exact_url = [(idx, r) for idx, r in feeds if r["url"] == needle or (needle_norm and normalize_url_key(r["url"]) == needle_norm)]
          if exact_url:
              matches = exact_url
          else:
              exact_title = [
                  (idx, r)
                  for idx, r in feeds
                  if (r["title"] and r["title"].lower() == needle_low)
                  or (db_titles.get(r["url"], "").lower() == needle_low)
              ]
              if exact_title:
                  matches = exact_title
              else:
                  matches = [
                      (idx, r)
                      for idx, r in feeds
                      if needle_low in r["url"].lower()
                      or (r["title"] and needle_low in r["title"].lower())
                      or (needle_low in db_titles.get(r["url"], "").lower())
                  ]

          if not matches:
              msg = f"No feed matching {args.match!r}"
              if args.json:
                  print(json.dumps({"status": "not_found", "match": args.match, "message": msg}))
              else:
                  print(msg, file=sys.stderr)
              return 1

          if len(matches) > 1 and not args.all:
              candidates = [
                  {
                      "url": r["url"],
                      "title": r["title"] or db_titles.get(r["url"]),
                      "tags": r["tags"],
                  }
                  for _idx, r in matches
              ]
              if args.json:
                  print(json.dumps({"status": "ambiguous", "match": args.match, "candidates": candidates}, ensure_ascii=False, indent=2))
              else:
                  print(f"Ambiguous match {args.match!r}; {len(candidates)} feeds matched:", file=sys.stderr)
                  for c in candidates:
                      print(f"  - {c['title'] or '(untitled)'} | {c['url']}", file=sys.stderr)
              return 2

          remove_indices = {idx for idx, _r in matches}
          removed = [
              {"url": r["url"], "title": r["title"] or db_titles.get(r["url"]), "tags": r["tags"]}
              for _idx, r in matches
          ]
          new_records = [r for idx, r in enumerate(records) if idx not in remove_indices]
          write_urls_atomic(urls_path, new_records)

          cleanup_status = None
          if args.purge_cache and new_records:
              locked, _pid = check_cache_lock(cache_path)
              if locked:
                  cleanup_status = "skipped_locked"
              elif os.path.exists(cache_path):
                  cmd = [NEWSBOAT_BIN, "-u", urls_path, "-c", cache_path]
                  if os.path.exists(cfg_path):
                      cmd.extend(["-C", cfg_path])
                  cmd.append("--cleanup")
                  res = subprocess.run(cmd, capture_output=True, text=True, timeout=30)
                  cleanup_status = "cleaned" if res.returncode == 0 else "error"

          payload = {"status": "removed", "removed": removed, "cleanup": cleanup_status}
          if args.json:
              print(json.dumps(payload, ensure_ascii=False, indent=2))
          else:
              for rem in removed:
                  print(f"removed: {rem['title'] or rem['url']} ({rem['url']})")
          return 0


      def cmd_feeds(args):
          urls_path, cache_path, _cfg_path = get_paths()
          records = parse_urls_file(urls_path)
          feeds = [r for r in records if r["kind"] == "feed"]
          queries = [r for r in records if r["kind"] == "query"]

          counts = {}
          conn = open_cache_ro(cache_path)
          if conn is not None:
              try:
                  sql = """
                      SELECT f.rssurl, f.title,
                             SUM(CASE WHEN i.unread = 1 AND i.deleted = 0 THEN 1 ELSE 0 END) AS unread_count,
                             SUM(CASE WHEN i.deleted = 0 THEN 1 ELSE 0 END) AS total_count
                      FROM rss_feed f
                      LEFT JOIN rss_item i ON i.feedurl = f.rssurl
                      GROUP BY f.rssurl
                  """
                  for row in conn.execute(sql):
                      counts[row["rssurl"]] = {
                          "db_title": row["title"],
                          "unread_count": row["unread_count"] or 0,
                          "total_count": row["total_count"] or 0,
                      }
              finally:
                  conn.close()

          out_feeds = []
          for r in feeds:
              if args.tag and args.tag not in r["tags"]:
                  continue
              c = counts.get(r["url"])
              eff_title = r["title"] or (c["db_title"] if c else None) or r["url"]
              out_feeds.append({
                  "url": r["url"],
                  "title": eff_title,
                  "tags": r["tags"],
                  "is_youtube": is_youtube_url(r["url"]),
                  "unread_count": c["unread_count"] if c else None,
                  "total_count": c["total_count"] if c else None,
              })

          if args.json:
              print(json.dumps({"urls_file": urls_path, "feeds": out_feeds, "queries": [q["spec"] for q in queries]}, ensure_ascii=False, indent=2))
          else:
              if not out_feeds:
                  print("No matching feeds configured.")
                  return 0
              for f in out_feeds:
                  yt = " [YT]" if f["is_youtube"] else ""
                  tags = (" (" + " ".join("#" + t for t in f["tags"]) + ")") if f["tags"] else ""
                  cnt = f" [{f['unread_count']}/{f['total_count']} unread]" if f["unread_count"] is not None else " [not yet synced]"
                  print(f"{f['title']}{yt}{tags}{cnt} | {f['url']}")
          return 0


      def cmd_reload(args):
          urls_path, cache_path, cfg_path = get_paths()
          rc, payload = run_reload(urls_path, cache_path, cfg_path, cleanup=args.cleanup, timeout=args.timeout, strict=args.strict)
          if args.json:
              print(json.dumps(payload, ensure_ascii=False, indent=2))
          else:
              if payload["status"] == "skipped_locked":
                  print(payload["message"])
              else:
                  print(f"reloaded {payload['feeds_count']} feed(s): {payload['unread_count']} unread / {payload['total_count']} total")
          return rc


      def query_items(args, force_unread=None, search_query=None):
          urls_path, cache_path, _cfg_path = get_paths()
          records = parse_urls_file(urls_path)
          active_map = {r["url"]: r for r in records if r["kind"] == "feed"}
          if args.tag:
              active_map = {u: r for u, r in active_map.items() if args.tag in r["tags"]}

          conn = open_cache_ro(cache_path)
          if conn is None:
              if args.json:
                  print(json.dumps({"items": [], "cache_exists": False}))
              else:
                  print(f"No cache database found at {cache_path} (run newsboat-ctl reload first).")
              return 0

          try:
              clauses = ["i.deleted = 0"]
              params = []
              if force_unread is True or getattr(args, "unread", False):
                  clauses.append("i.unread = 1")
              elif getattr(args, "read", False):
                  clauses.append("i.unread = 0")

              since_ts = parse_since(getattr(args, "since", None))
              if since_ts is not None:
                  clauses.append("i.pubDate >= ?")
                  params.append(since_ts)

              if search_query:
                  like = f"%{search_query}%"
                  clauses.append("(i.title LIKE ? OR i.content LIKE ? OR i.author LIKE ? OR f.title LIKE ?)")
                  params.extend([like, like, like, like])

              if not getattr(args, "include_removed", False):
                  if not active_map:
                      if args.json:
                          print(json.dumps({"items": [], "cache_exists": True}))
                      else:
                          print("No matching feeds configured.")
                      return 0
                  placeholders = ",".join("?" for _ in active_map)
                  clauses.append(f"i.feedurl IN ({placeholders})")
                  params.extend(active_map.keys())

              sql = f"""
                  SELECT i.id, i.title, i.author, i.url, i.feedurl, i.pubDate, i.content, i.enclosure_description, i.unread,
                         f.title AS db_feed_title
                  FROM rss_item i
                  LEFT JOIN rss_feed f ON i.feedurl = f.rssurl
                  WHERE {' AND '.join(clauses)}
                  ORDER BY i.pubDate DESC, i.id DESC
              """
              rows = conn.execute(sql, params).fetchall()
          finally:
              conn.close()

          feed_filter = (getattr(args, "feed", None) or "").strip().lower()
          yt_only = getattr(args, "youtube_only", False)
          no_yt = getattr(args, "no_youtube", False)
          no_shorts = getattr(args, "no_shorts", False)
          include_snippet = getattr(args, "snippet", False)
          limit = max(1, getattr(args, "limit", 30))

          items = []
          for row in rows:
              rec = active_map.get(row["feedurl"])
              feed_title = (rec["title"] if rec and rec["title"] else None) or row["db_feed_title"] or row["feedurl"]
              tags = rec["tags"] if rec else []
              if feed_filter and feed_filter not in feed_title.lower() and feed_filter not in (row["feedurl"] or "").lower():
                  continue
              yt = is_youtube_url(row["url"]) or is_youtube_url(row["feedurl"])
              yt_short = is_youtube_short_url(row["url"])
              if yt_only and not yt:
                  continue
              if no_yt and yt:
                  continue
              if no_shorts and yt_short:
                  continue
              item = {
                  "id": row["id"],
                  "title": row["title"] or "(untitled)",
                  "author": row["author"] or "",
                  "url": row["url"] or "",
                  "feed_url": row["feedurl"] or "",
                  "feed_title": feed_title,
                  "tags": tags,
                  "pub_date": row["pubDate"] or 0,
                  "published_local": format_ts(row["pubDate"]),
                  "unread": bool(row["unread"]),
                  "is_youtube": yt,
                  "is_youtube_short": yt_short,
              }
              if include_snippet:
                  raw_body = row["content"] or row["enclosure_description"] or ""
                  item["snippet"] = clean_youtube_text(raw_body) if yt else strip_html(raw_body)
              items.append(item)
              if len(items) >= limit:
                  break

          if args.json:
              print(json.dumps({"items": items, "count": len(items), "cache_exists": True}, ensure_ascii=False, indent=2))
          else:
              if not items:
                  print("No matching items.")
                  return 0
              for it in items:
                  yt_tag = " [YT Short]" if it["is_youtube_short"] else (" [YT]" if it["is_youtube"] else "")
                  tag_str = (" (" + " ".join("#" + t for t in it["tags"]) + ")") if it["tags"] else ""
                  print(f"[{it['published_local']}]{yt_tag} {it['feed_title']} — {it['title']}{tag_str} | {it['url']} (id:{it['id']})")
                  if include_snippet and it.get("snippet"):
                      print(f"  {it['snippet']}")
          return 0


      def cmd_show(args):
          _urls_path, cache_path, _cfg_path = get_paths()
          conn = open_cache_ro(cache_path)
          if conn is None:
              print(f"No cache database found at {cache_path}", file=sys.stderr)
              return 1
          try:
              row = conn.execute(
                  """
                  SELECT i.id, i.title, i.author, i.url, i.feedurl, i.pubDate, i.content, i.enclosure_description, i.unread,
                         f.title AS db_feed_title
                  FROM rss_item i
                  LEFT JOIN rss_feed f ON i.feedurl = f.rssurl
                  WHERE i.id = ? AND i.deleted = 0
                  """,
                  (args.id,),
              ).fetchone()
          finally:
              conn.close()
          if row is None:
              print(f"Item {args.id} not found", file=sys.stderr)
              return 1
          yt = is_youtube_url(row["url"]) or is_youtube_url(row["feedurl"])
          raw_body = row["content"] or row["enclosure_description"] or ""
          payload = {
              "id": row["id"],
              "title": row["title"] or "(untitled)",
              "author": row["author"] or "",
              "url": row["url"] or "",
              "feed_url": row["feedurl"] or "",
              "feed_title": row["db_feed_title"] or row["feedurl"],
              "published_local": format_ts(row["pubDate"]),
              "unread": bool(row["unread"]),
              "is_youtube": yt,
              "is_youtube_short": is_youtube_short_url(row["url"]),
              "content_text": clean_youtube_text(raw_body, max_len=4000) if yt else strip_html(raw_body, max_len=4000),
          }
          if args.json:
              print(json.dumps(payload, ensure_ascii=False, indent=2))
          else:
              print(f"# {payload['title']}\nFeed: {payload['feed_title']} | Published: {payload['published_local']}\nURL: {payload['url']}\n\n{payload['content_text']}")
          return 0


      def add_item_filter_args(sub):
          sub.add_argument("--tag", help="Filter by feed tag")
          sub.add_argument("--feed", help="Filter by feed title or URL substring")
          sub.add_argument("--since", help="Relative duration (24h, 7d) or YYYY-MM-DD")
          sub.add_argument("--youtube-only", action="store_true", help="Only return YouTube items")
          sub.add_argument("--no-youtube", action="store_true", help="Exclude YouTube items")
          sub.add_argument("--no-shorts", action="store_true", help="Exclude YouTube Shorts (/shorts/)")
          sub.add_argument("--include-removed", action="store_true", help="Include items whose feeds were removed from urls")
          sub.add_argument("--limit", type=int, default=30, help="Maximum items to return (default 30)")
          sub.add_argument("--snippet", action="store_true", help="Include plain-text snippet (max 240 chars)")
          sub.add_argument("--json", action="store_true", help="Output JSON")


      def build_parser():
          parser = argparse.ArgumentParser(prog="newsboat-ctl", description="Manage Newsboat RSS feeds and query cache.db safely.")
          sub = parser.add_subparsers(dest="command", required=True)

          p_add = sub.add_parser("add", help="Add an RSS/Atom feed, webpage (autodiscovery), or YouTube channel")
          p_add.add_argument("target", help="Feed URL, website URL, or YouTube channel/@handle")
          p_add.add_argument("extra_tags", nargs="*", help="Optional positional tags")
          p_add.add_argument("--title", help="Custom feed title override (~Title)")
          p_add.add_argument("--tag", action="append", help="Tag to assign (repeatable)")
          p_add.add_argument("--no-verify", action="store_true", help="Skip live HTTP/XML check")
          p_add.add_argument("--no-reload", action="store_true", help="Do not run newsboat reload after adding")
          p_add.add_argument("--json", action="store_true", help="Output JSON")
          p_add.set_defaults(func=cmd_add)

          p_rm = sub.add_parser("remove", help="Remove matching feed(s) from urls")
          p_rm.add_argument("match", help="Exact URL, ~Title, or substring to match")
          p_rm.add_argument("--all", action="store_true", help="Remove all matching feeds when >1 match")
          p_rm.add_argument("--purge-cache", action="store_true", help="Run newsboat --cleanup after removal")
          p_rm.add_argument("--json", action="store_true", help="Output JSON")
          p_rm.set_defaults(func=cmd_remove)

          p_feeds = sub.add_parser("feeds", help="List configured feeds and unread counts")
          p_feeds.add_argument("--tag", help="Filter by tag")
          p_feeds.add_argument("--json", action="store_true", help="Output JSON")
          p_feeds.set_defaults(func=cmd_feeds)

          p_reload = sub.add_parser("reload", help="Reload feeds via newsboat -x reload (respects cache.db.lock)")
          p_reload.add_argument("--cleanup", action="store_true", help="Pass --cleanup to newsboat")
          p_reload.add_argument("--timeout", type=int, default=60, help="Reload timeout in seconds")
          p_reload.add_argument("--strict", action="store_true", help="Exit 3 if interactive newsboat holds cache lock")
          p_reload.add_argument("--json", action="store_true", help="Output JSON")
          p_reload.set_defaults(func=cmd_reload)

          p_unread = sub.add_parser("unread", help="Query unread items from cache.db (read-only)")
          add_item_filter_args(p_unread)
          p_unread.set_defaults(func=lambda a: query_items(a, force_unread=True))

          p_items = sub.add_parser("items", help="Query recent items from cache.db (read-only)")
          add_item_filter_args(p_items)
          p_items.add_argument("--unread", action="store_true", help="Only unread items")
          p_items.add_argument("--read", action="store_true", help="Only read items")
          p_items.set_defaults(func=lambda a: query_items(a, force_unread=None))

          p_search = sub.add_parser("search", help="Search items in cache.db (read-only)")
          p_search.add_argument("query", help="Search substring")
          add_item_filter_args(p_search)
          p_search.add_argument("--unread", action="store_true", help="Only unread items")
          p_search.add_argument("--read", action="store_true", help="Only read items")
          p_search.set_defaults(func=lambda a: query_items(a, force_unread=None, search_query=a.query))

          p_show = sub.add_parser("show", help="Show a single cached item by numeric ID")
          p_show.add_argument("id", type=int, help="rss_item.id")
          p_show.add_argument("--json", action="store_true", help="Output JSON")
          p_show.set_defaults(func=cmd_show)

          return parser


      def main():
          parser = build_parser()
          args = parser.parse_args()
          try:
              rc = args.func(args)
              sys.exit(rc)
          except Exception as exc:
              if getattr(args, "json", False):
                  print(json.dumps({"status": "error", "message": str(exc)}, ensure_ascii=False))
              else:
                  print(f"error: {exc}", file=sys.stderr)
              sys.exit(1)


      if __name__ == "__main__":
          main()
    '';
}
