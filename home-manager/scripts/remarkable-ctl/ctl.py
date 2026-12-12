import argparse
import dataclasses
import datetime
import hashlib
import json
import os
import posixpath
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Tuple


DEFAULT_READING_DIR = "/Reading"
DEFAULT_INBOX_DIR = "/Inbox"
DEFAULT_DOWNLOAD_DIR = "~/Downloads/reMarkable"
DEFAULT_FONT_FAMILY = "Reforma 1969"
DEFAULT_SANS_FONT_FAMILY = "Reforma 2018"
PAIRING_URL = "https://my.remarkable.com/device/browser/connect"
IMAGE_MAX_BYTES = 8 * 1024 * 1024
IMAGE_TIMEOUT_SECS = 8.0
SUPPORTED_IMAGE_EXTS = {".png", ".jpg", ".jpeg", ".gif", ".svg", ".webp"}


def _env_bin(env_key: str, fallback: str) -> str:
    return os.environ.get(env_key) or fallback


def get_bins() -> Dict[str, str]:
    return {
        "rmapi": _env_bin("REMARKABLE_RMAPI", "rmapi"),
        "defuddle": _env_bin("REMARKABLE_DEFUDDLE", "defuddle"),
        "pandoc": _env_bin("REMARKABLE_PANDOC", "pandoc"),
        "typst": _env_bin("REMARKABLE_TYPST", "typst"),
        "font_path": os.environ.get("REMARKABLE_FONT_PATH", ""),
        "browser_ctl": _env_bin("REMARKABLE_BROWSER_CTL", "nixos-browser-ctl"),
        "clipboard_paste": os.environ.get("REMARKABLE_CLIPBOARD_PASTE", ""),
        "rofi": os.environ.get("REMARKABLE_ROFI", ""),
        "notify": os.environ.get("REMARKABLE_NOTIFY", ""),
        "icon_notebook": os.environ.get("REMARKABLE_ICON_NOTEBOOK", ""),
        "icon_panicked": os.environ.get("REMARKABLE_ICON_PANICKED", ""),
    }


@dataclasses.dataclass
class RemarkableConfig:
    reading_dir: str
    inbox_dir: str
    download_dir: Path
    download_dir_display: str
    font_family: str
    sans_font_family: str


def normalize_remote_dir(path: str) -> str:
    cleaned = (path or "/").strip()
    if not cleaned:
        return "/"
    if not cleaned.startswith("/"):
        cleaned = "/" + cleaned
    norm = posixpath.normpath(cleaned)
    if not norm.startswith("/"):
        norm = "/" + norm
    return norm


def config_path() -> Path:
    base = Path(os.environ.get("XDG_CONFIG_HOME") or (Path.home() / ".config"))
    return base / "remarkable" / "config.json"


def load_config() -> RemarkableConfig:
    raw: Dict[str, Any] = {}
    cfg_file = config_path()
    if cfg_file.is_file():
        try:
            loaded = json.loads(cfg_file.read_text(encoding="utf-8"))
            if isinstance(loaded, dict):
                raw = loaded
        except (OSError, json.JSONDecodeError):
            raw = {}

    reading_dir = normalize_remote_dir(str(raw.get("readingDir") or DEFAULT_READING_DIR))
    inbox_dir = normalize_remote_dir(str(raw.get("inboxDir") or DEFAULT_INBOX_DIR))
    dl_display = str(raw.get("downloadDir") or DEFAULT_DOWNLOAD_DIR)
    dl_path = Path(os.path.expanduser(dl_display))
    font_family = str(raw.get("fontFamily") or DEFAULT_FONT_FAMILY)
    sans_font_family = str(raw.get("sansFontFamily") or DEFAULT_SANS_FONT_FAMILY)
    return RemarkableConfig(
        reading_dir=reading_dir,
        inbox_dir=inbox_dir,
        download_dir=dl_path,
        download_dir_display=dl_display,
        font_family=font_family,
        sans_font_family=sans_font_family,
    )


def resolve_rmapi_config_path() -> Path:
    env_cfg = os.environ.get("RMAPI_CONFIG")
    if env_cfg:
        return Path(os.path.expanduser(env_cfg))

    home_cfg = Path.home() / ".rmapi"
    if home_cfg.exists():
        return home_cfg

    if sys.platform == "darwin":
        xdg_base = Path.home() / "Library" / "Application Support"
    else:
        xdg_base = Path(os.environ.get("XDG_CONFIG_HOME") or (Path.home() / ".config"))
    return xdg_base / "rmapi" / "rmapi.conf"


def has_rmapi_credentials(cfg_path: Optional[Path] = None) -> bool:
    p = cfg_path or resolve_rmapi_config_path()
    if not p.is_file():
        return False
    try:
        text = p.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return False
    has_device = bool(re.search(r"^\s*devicetoken\s*:\s*\S+", text, re.MULTILINE))
    has_user = bool(re.search(r"^\s*usertoken\s*:\s*\S+", text, re.MULTILINE))
    return has_device or has_user


class RemarkableError(RuntimeError):
    """Structured error surfaced cleanly in CLI and JSON output."""

    def __init__(self, message: str, *, code: int = 1, hint: str = "") -> None:
        super().__init__(message)
        self.code = code
        self.hint = hint


def require_auth() -> Path:
    cfg_path = resolve_rmapi_config_path()
    if not has_rmapi_credentials(cfg_path):
        raise RemarkableError(
            "reMarkable Cloud is not authenticated yet.",
            code=2,
            hint=(
                f"Run 'remarkable-ctl auth' (or 'rmapi') and enter a one-time code from "
                f"{PAIRING_URL} (credentials will be saved to {cfg_path})."
            ),
        )
    return cfg_path


def run_rmapi(
    args: Sequence[str],
    *,
    json_output: bool = False,
    cwd: Optional[Path] = None,
    timeout: float = 60.0,
) -> subprocess.CompletedProcess:
    bins = get_bins()
    cmd = [bins["rmapi"], "-ni"]
    if json_output:
        cmd.append("-json")
    cmd.extend(args)
    try:
        return subprocess.run(
            cmd,
            cwd=str(cwd) if cwd else None,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
    except FileNotFoundError as exc:
        raise RemarkableError(f"rmapi binary not found: {bins['rmapi']}") from exc
    except subprocess.TimeoutExpired as exc:
        raise RemarkableError(f"rmapi timed out after {int(timeout)}s") from exc


def _extract_rmapi_error(res: subprocess.CompletedProcess) -> str:
    combined = ((res.stderr or "") + "\n" + (res.stdout or "")).strip()
    lines = [ln.strip() for ln in combined.splitlines() if ln.strip()]
    if not lines:
        return f"rmapi exited with status {res.returncode}"
    return "\n".join(lines[-4:])


def _parse_json_stdout(text: str) -> Any:
    raw = text.strip()
    if not raw:
        return []
    try:
        return json.loads(raw)
    except json.JSONDecodeError:
        # rmapi occasionally emits a log line before the JSON array
        start = raw.find("[")
        end = raw.rfind("]")
        if start != -1 and end != -1 and end > start:
            return json.loads(raw[start:end + 1])
        raise


def normalize_rmapi_nodes(
    raw_nodes: List[Dict[str, Any]],
    *,
    base_dir: Optional[str] = None,
) -> List[Dict[str, Any]]:
    by_id: Dict[str, Dict[str, Any]] = {}
    for node in raw_nodes:
        nid = str(node.get("id") or "")
        if nid:
            by_id[nid] = node

    def resolve_path(node: Dict[str, Any]) -> str:
        name = str(node.get("name") or "")
        if base_dir is not None:
            return posixpath.join(normalize_remote_dir(base_dir), name)
        parts: List[str] = [name]
        seen = {str(node.get("id") or "")}
        parent_id = str(node.get("parent") or "")
        while parent_id and parent_id in by_id and parent_id not in seen:
            seen.add(parent_id)
            parent = by_id[parent_id]
            parts.append(str(parent.get("name") or ""))
            parent_id = str(parent.get("parent") or "")
        parts.reverse()
        return "/" + "/".join(p.strip("/") for p in parts if p)

    entries: List[Dict[str, Any]] = []
    for node in raw_nodes:
        raw_type = str(node.get("type") or "")
        kind = "dir" if raw_type == "CollectionType" else "file"
        entries.append(
            {
                "id": str(node.get("id") or ""),
                "name": str(node.get("name") or ""),
                "type": kind,
                "raw_type": raw_type,
                "path": resolve_path(node),
                "modified_client": str(node.get("modifiedClient") or ""),
                "starred": bool(node.get("starred", False)),
                "tags": list(node.get("tags") or []),
                "current_page": int(node.get("currentPage") or 0),
                "parent": str(node.get("parent") or ""),
            }
        )
    entries.sort(key=lambda e: (0 if e["type"] == "dir" else 1, e["path"].casefold()))
    return entries


def ensure_remote_dir(remote_dir: str) -> str:
    norm = normalize_remote_dir(remote_dir)
    if norm == "/":
        return "/"
    require_auth()
    parts = [p for p in norm.split("/") if p]
    current = ""
    for part in parts:
        current = f"{current}/{part}"
        res = run_rmapi(["mkdir", current])
        if res.returncode != 0:
            err_text = _extract_rmapi_error(res)
            if "already exists" not in err_text.lower():
                raise RemarkableError(f"Failed to create remote directory {current}: {err_text}")
    return norm


# ---------------------------------------------------------------------------
# Browser Extension Bridge (nixos-browser-ctl) & Desktop Helpers
# ---------------------------------------------------------------------------

def is_http_url(url: Optional[str]) -> bool:
    if not url:
        return False
    val = url.strip()
    if not val or "\n" in val or "\r" in val:
        return False
    parsed = urllib.parse.urlparse(val)
    return parsed.scheme in ("http", "https") and bool(parsed.netloc)


def _notify_desktop(
    summary: str,
    body: str = "",
    *,
    urgency: str = "normal",
    timeout_ms: int = 5000,
    sync_tag: Optional[str] = "remarkable-send",
    transient: bool = False,
) -> None:
    bins = get_bins()
    notify_bin = bins["notify"]
    if not notify_bin:
        return
    cmd = [notify_bin, "-u", urgency, "-t", str(timeout_ms)]
    icon_path = bins["icon_panicked"] if urgency == "critical" else bins["icon_notebook"]
    if icon_path:
        cmd.extend(["-n", icon_path])
    if transient:
        cmd.append("-e")
    if sync_tag:
        cmd.extend(["-h", f"string:synchronous:{sync_tag}"])
    cmd.append(summary)
    if body:
        cmd.append(body)
    try:
        subprocess.run(cmd, check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except OSError:
        pass


def _run_browser_ctl(
    args: Sequence[str],
    *,
    browser: Optional[str] = None,
    timeout: float = 45.0,
) -> Tuple[int, Optional[Dict[str, Any]], str]:
    bins = get_bins()
    cmd: List[str] = [bins["browser_ctl"], *args, "--json"]
    if browser:
        cmd.extend(["--browser", browser])
    try:
        res = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
    except FileNotFoundError:
        return 127, None, f"Browser bridge CLI not found: {bins['browser_ctl']}"
    except subprocess.TimeoutExpired:
        return 124, None, f"Browser bridge timed out after {int(timeout)}s"
    except OSError as exc:
        return 1, None, str(exc)

    parsed: Optional[Dict[str, Any]] = None
    out = res.stdout.strip()
    if out.startswith("{"):
        try:
            loaded = json.loads(out)
            if isinstance(loaded, dict):
                parsed = loaded
        except json.JSONDecodeError:
            parsed = None

    err = ""
    if parsed and parsed.get("error"):
        err = str(parsed["error"])
    elif res.returncode != 0:
        err = (res.stderr or res.stdout or f"exit status {res.returncode}").strip()
    return res.returncode, parsed, err


def get_browser_active_tab(*, browser: Optional[str] = None) -> Optional[Dict[str, Any]]:
    rc, data, _err = _run_browser_ctl(["active-tab"], browser=browser, timeout=5.0)
    if data is None:
        return None
    if not data.get("ok"):
        return None
    url = str(data.get("url") or "").strip()
    title = str(data.get("title") or "").strip()
    browser_id = str(data.get("browser") or "unknown").strip()
    browser_name = str(data.get("browserName") or browser_id.title()).strip()
    tab_obj = data.get("tab") if isinstance(data.get("tab"), dict) else {}
    return {
        "found": bool(data.get("found")) and is_http_url(url),
        "is_http": is_http_url(url),
        "url": url,
        "title": title,
        "browser": browser_id,
        "browser_name": browser_name,
        "tab_id": tab_obj.get("id"),
        "connected": True,
        "rc": rc,
    }


def read_clipboard_url() -> Optional[str]:
    bins = get_bins()
    paste_spec = bins["clipboard_paste"]
    cmd = shlex.split(paste_spec) if paste_spec else []
    if not cmd:
        if sys.platform == "darwin":
            cmd = ["/usr/bin/pbpaste"]
        elif shutil.which("wl-paste"):
            cmd = ["wl-paste", "-n"]
        else:
            return None
    try:
        res = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            timeout=1.0,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if res.returncode != 0:
        return None
    val = res.stdout.strip()
    return val if is_http_url(val) else None


def prompt_url_rofi(suggested_url: Optional[str] = None) -> Optional[str]:
    bins = get_bins()
    rofi = bins["rofi"] or shutil.which("rofi") or ""
    if not rofi:
        return None
    options: List[str] = []
    mesg = "Enter or paste an article URL to convert & send to reMarkable"
    if suggested_url:
        options.append(suggested_url)
        mesg = "Press Enter to send clipboard URL, or type/paste another URL"
    theme_parts = [
        'entry { placeholder: "https://..."; }',
        "window { width: 38em; }",
    ]
    if options:
        theme_parts.append("listview { lines: 1; }")
    else:
        theme_parts.append("listview { enabled: false; }")
    cmd = [
        rofi,
        "-dmenu",
        "-i",
        "-p",
        "reMarkable URL",
        "-mesg",
        mesg,
        "-theme-str",
        "\n".join(theme_parts),
    ]
    try:
        res = subprocess.run(
            cmd,
            input="\n".join(options),
            capture_output=True,
            text=True,
            check=False,
        )
    except OSError:
        return None
    if res.returncode != 0:
        return None
    chosen = res.stdout.strip()
    return chosen or None


# ---------------------------------------------------------------------------
# Defuddle + Markdown Frontmatter + Reforma 1969 Typst PDF Rendering
# ---------------------------------------------------------------------------

@dataclasses.dataclass
class ArticleDocument:
    title: str
    markdown: str
    author: str = ""
    published: str = ""
    source_url: str = ""
    site: str = ""
    domain: str = ""
    description: str = ""
    image_url: str = ""
    lang: str = "en"


def parse_yaml_frontmatter(text: str) -> Tuple[Dict[str, str], str]:
    """Lightweight YAML frontmatter splitter for Markdown files."""
    if not text.startswith("---"):
        return {}, text
    lines = text.splitlines()
    if not lines or lines[0].strip() != "---":
        return {}, text
    end_idx = None
    for idx in range(1, len(lines)):
        if lines[idx].strip() in ("---", "..."):
            end_idx = idx
            break
    if end_idx is None:
        return {}, text

    meta: Dict[str, str] = {}
    for line in lines[1:end_idx]:
        if ":" not in line or line.startswith((" ", "\t", "-")):
            continue
        key, val = line.split(":", 1)
        key = key.strip().lower()
        val = val.strip()
        if len(val) >= 2 and ((val[0] == '"' and val[-1] == '"') or (val[0] == "'" and val[-1] == "'")):
            val = val[1:-1]
        if key and val:
            meta[key] = val

    body = "\n".join(lines[end_idx + 1:]).lstrip("\n")
    return meta, body


def sanitize_filename(title: str, fallback: str = "Article") -> str:
    text = re.sub(r"[\x00-\x1f\x7f/\\:*?\"<>|]+", " ", title or "")
    text = re.sub(r"\s+", " ", text).strip(" .-")
    if not text:
        text = fallback
    if len(text) > 120:
        text = text[:120].rstrip(" .-")
    return text


def _normalize_lang(raw_lang: str) -> str:
    code = (raw_lang or "").strip().lower().split("-")[0].split("_")[0]
    if re.fullmatch(r"[a-z]{2}", code):
        return code
    return "en"


def extract_url_with_defuddle(url: str) -> ArticleDocument:
    if not is_http_url(url):
        raise RemarkableError(f"Invalid HTTP(S) URL: {url}")
    bins = get_bins()
    parsed_url = urllib.parse.urlparse(url)
    domain = parsed_url.netloc.removeprefix("www.")

    try:
        res = subprocess.run(
            [bins["defuddle"], "parse", url, "--md", "--json"],
            capture_output=True,
            text=True,
            timeout=45.0,
            check=False,
        )
    except FileNotFoundError as exc:
        raise RemarkableError(f"defuddle binary not found: {bins['defuddle']}") from exc
    except subprocess.TimeoutExpired as exc:
        raise RemarkableError(f"Timed out fetching article with defuddle: {url}") from exc

    if res.returncode != 0:
        detail = (res.stderr or res.stdout or f"exit status {res.returncode}").strip()
        raise RemarkableError(f"defuddle failed to parse {url}: {detail}")

    data: Optional[Dict[str, Any]] = None
    try:
        loaded = json.loads(res.stdout)
        if isinstance(loaded, dict):
            data = loaded
    except json.JSONDecodeError:
        data = None

    if data is not None:
        md = str(data.get("content") or "").strip()
        title = str(data.get("title") or "").strip()
        author = str(data.get("author") or "").strip()
        published = str(data.get("published") or "").strip()
        site = str(data.get("site") or "").strip()
        if site == author:
            site = ""
        desc = str(data.get("description") or "").strip()
        image_url = str(data.get("image") or "").strip()
        lang = _normalize_lang(str(data.get("language") or ""))
        dom = str(data.get("domain") or domain).strip().removeprefix("www.")
    else:
        meta, md = parse_yaml_frontmatter(res.stdout)
        md = md.strip()
        title = meta.get("title", "")
        author = meta.get("author", "")
        published = meta.get("published") or meta.get("date") or ""
        site = meta.get("site", "")
        desc = meta.get("description", "")
        image_url = meta.get("image") or meta.get("cover") or ""
        lang = _normalize_lang(meta.get("lang", ""))
        dom = domain

    if not md:
        raise RemarkableError(
            f"defuddle extracted empty content for {url}. "
            "The site may require login, JavaScript rendering, or block automated requests."
        )

    if not title:
        m = re.search(r"^#\s+(.+)$", md, re.MULTILINE)
        title = m.group(1).strip() if m else (dom or "Web Article")

    return ArticleDocument(
        title=title,
        markdown=md,
        author=author,
        published=published,
        source_url=url,
        site=site,
        domain=dom,
        description=desc,
        image_url=image_url,
        lang=lang,
    )


def article_from_extracted_payload(
    payload: Dict[str, Any],
    *,
    fallback_url: str = "",
) -> ArticleDocument:
    raw = payload.get("article") if isinstance(payload.get("article"), dict) else payload
    if not isinstance(raw, dict):
        raise RemarkableError("Extracted article payload must be a JSON object.")

    source_url = str(raw.get("url") or raw.get("source_url") or fallback_url or "").strip()
    parsed_url = urllib.parse.urlparse(source_url) if is_http_url(source_url) else None
    fallback_domain = parsed_url.netloc.removeprefix("www.") if parsed_url else ""

    markdown = str(raw.get("markdown") or raw.get("contentMarkdown") or raw.get("content") or "").strip()
    if not markdown:
        raise RemarkableError(
            f"Browser extraction returned empty content for {source_url or 'active tab'}."
        )

    title = str(raw.get("title") or "").strip()
    if not title:
        m = re.search(r"^#\s+(.+)$", markdown, re.MULTILINE)
        title = m.group(1).strip() if m else (fallback_domain or "Web Article")

    author = str(raw.get("author") or "").strip()
    site = str(raw.get("site") or "").strip()
    if site and site == author:
        site = ""

    return ArticleDocument(
        title=title,
        markdown=markdown,
        author=author,
        published=str(raw.get("published") or "").strip(),
        source_url=source_url,
        site=site,
        domain=str(raw.get("domain") or fallback_domain).strip().removeprefix("www."),
        description=str(raw.get("description") or "").strip(),
        image_url=str(raw.get("image") or raw.get("image_url") or "").strip(),
        lang=_normalize_lang(str(raw.get("lang") or raw.get("language") or "")),
    )


def extract_browser_active_tab(*, browser: Optional[str] = None) -> ArticleDocument:
    rc, data, err = _run_browser_ctl(["extract"], browser=browser, timeout=50.0)
    if rc != 0 or not data or not data.get("ok"):
        raise RemarkableError(
            f"Browser tab extraction failed: {err or 'no connected browser'}",
            hint="Ensure Zen or Helium is open with the NixOS Integration extension connected.",
        )
    return article_from_extracted_payload(data)


def extract_url_via_browser(url: str, *, browser: Optional[str] = None) -> ArticleDocument:
    if not is_http_url(url):
        raise RemarkableError(f"Invalid HTTP(S) URL: {url}")
    rc, data, err = _run_browser_ctl(["extract-url", url], browser=browser, timeout=60.0)
    if rc != 0 or not data or not data.get("ok"):
        raise RemarkableError(
            f"Browser URL extraction failed for {url}: {err or 'no connected browser'}",
            hint="Ensure Zen or Helium is open with the NixOS Integration extension connected.",
        )
    return article_from_extracted_payload(data, fallback_url=url)


def extract_url_with_fallback(
    url: str,
    *,
    via_browser: bool = False,
    allow_browser_fallback: bool = True,
    browser: Optional[str] = None,
) -> ArticleDocument:
    if not is_http_url(url):
        raise RemarkableError(f"Invalid HTTP(S) URL: {url}")

    if via_browser:
        return extract_url_via_browser(url, browser=browser)

    try:
        return extract_url_with_defuddle(url)
    except RemarkableError as direct_err:
        if not allow_browser_fallback:
            raise
        try:
            return extract_url_via_browser(url, browser=browser)
        except RemarkableError as browser_err:
            raise RemarkableError(
                f"{direct_err} (browser fallback also failed: {browser_err})",
                hint=(
                    "Open a browser with the NixOS Integration extension enabled so "
                    "authenticated / JS-rendered pages can be extracted automatically."
                ),
            ) from direct_err


def load_markdown_file(path: Path, *, title_override: Optional[str] = None) -> ArticleDocument:
    if not path.is_file():
        raise RemarkableError(f"Markdown file not found: {path}")
    raw = path.read_text(encoding="utf-8", errors="replace")
    meta, body = parse_yaml_frontmatter(raw)
    body = body.strip()

    title = (title_override or "").strip() or meta.get("title", "").strip()
    if not title:
        m = re.match(r"^\s*#\s+(.+?)\s*(?:\n+|$)", body)
        if m:
            title = m.group(1).strip()
            body = body[m.end():].lstrip()
        else:
            title = path.stem.replace("_", " ").replace("-", " ").strip() or path.stem

    source_url = meta.get("source") or meta.get("url") or ""
    domain = ""
    if is_http_url(source_url):
        domain = urllib.parse.urlparse(source_url).netloc.removeprefix("www.")

    return ArticleDocument(
        title=title,
        markdown=body,
        author=meta.get("author", "").strip(),
        published=(meta.get("published") or meta.get("date") or "").strip(),
        source_url=source_url.strip(),
        site=meta.get("site", "").strip(),
        domain=domain,
        description=meta.get("description", "").strip(),
        image_url=(meta.get("image") or meta.get("cover") or "").strip(),
        lang=_normalize_lang(meta.get("lang", "")),
    )


def _guess_image_ext(url: str, content_type: str) -> str:
    ctype = (content_type or "").split(";")[0].strip().lower()
    ctype_map = {
        "image/png": ".png",
        "image/jpeg": ".jpg",
        "image/jpg": ".jpg",
        "image/gif": ".gif",
        "image/svg+xml": ".svg",
        "image/webp": ".webp",
    }
    if ctype in ctype_map:
        return ctype_map[ctype]
    parsed = urllib.parse.urlparse(url)
    ext = Path(parsed.path).suffix.lower()
    if ext in SUPPORTED_IMAGE_EXTS:
        return ext
    return ""


def _download_image(url: str, dest_dir: Path, *, referer: str = "") -> Optional[Path]:
    headers = {
        "User-Agent": "Mozilla/5.0 (X11; Linux x86_64; rv:136.0) Gecko/20100101 Firefox/136.0",
        # Omit */* so image CDNs do not content-negotiate AVIF (unsupported by Typst).
        "Accept": "image/png,image/jpeg,image/webp,image/gif,image/svg+xml",
    }
    if is_http_url(referer):
        headers["Referer"] = referer
    req = urllib.request.Request(url, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=IMAGE_TIMEOUT_SECS) as resp:
            ctype = resp.headers.get("Content-Type", "")
            ext = _guess_image_ext(url, ctype)
            if not ext:
                return None
            data = resp.read(IMAGE_MAX_BYTES + 1)
            if not data or len(data) > IMAGE_MAX_BYTES:
                return None
            digest = hashlib.sha256(url.encode("utf-8")).hexdigest()[:16]
            out_path = dest_dir / f"img_{digest}{ext}"
            out_path.write_bytes(data)
            return out_path
    except (OSError, urllib.error.URLError, ValueError):
        return None


def _resolve_image_asset(
    target: str,
    assets_dir: Path,
    *,
    base_url: str = "",
    base_dir: Optional[Path] = None,
    fetch_remote: bool = True,
    cache: Optional[Dict[str, Optional[Path]]] = None,
) -> Optional[Path]:
    cleaned = (target or "").strip().strip("<>")
    if not cleaned or cleaned.startswith("data:"):
        return None

    # Local Markdown mode (`send-md` passes `base_dir`): prefer existing local
    # files before falling back to a frontmatter `source_url`. Web articles
    # (`base_dir is None`) must never read from the local filesystem.
    if base_dir is not None and not is_http_url(cleaned) and not cleaned.startswith("//"):
        local_src = Path(os.path.expanduser(cleaned))
        if not local_src.is_absolute():
            local_src = (base_dir / local_src).resolve()
        if local_src.is_file() and local_src.suffix.lower() in SUPPORTED_IMAGE_EXTS:
            digest = hashlib.sha256(str(local_src).encode("utf-8")).hexdigest()[:16]
            copied = assets_dir / f"local_{digest}{local_src.suffix.lower()}"
            if not copied.exists():
                shutil.copy2(local_src, copied)
            return copied

    resolved_url = ""
    if is_http_url(cleaned):
        resolved_url = cleaned
    elif cleaned.startswith("//") and is_http_url(base_url):
        scheme = urllib.parse.urlparse(base_url).scheme or "https"
        resolved_url = f"{scheme}:{cleaned}"
    elif base_url and is_http_url(base_url):
        resolved_url = urllib.parse.urljoin(base_url, cleaned)

    if resolved_url:
        if not fetch_remote:
            return None
        if cache is not None and resolved_url in cache:
            return cache[resolved_url]
        local_img = _download_image(resolved_url, assets_dir, referer=base_url)
        if cache is not None:
            cache[resolved_url] = local_img
        return local_img

    return None


# Supports standard `![alt](url "title")`, angle-bracket `![alt](<url>)`, and URLs
# containing balanced parentheses (e.g. Wikipedia / Substack CDN transforms).
_MD_IMAGE_RE = re.compile(
    r"!\[([^\]]*)\]\((<[^>\n]+>|(?:[^()\s]+|\([^()\s]*\))+)(?:\s+(?:\"[^\"]*\"|'[^']*'))?\)"
)


def prepare_markdown_images(
    markdown: str,
    assets_dir: Path,
    *,
    base_url: str = "",
    base_dir: Optional[Path] = None,
    fetch_remote: bool = True,
) -> str:
    """
    Resolve images in Markdown into local files inside `assets_dir` so Typst
    can embed them reliably in their exact article positions, falling back to an
    italic caption when an image cannot be fetched or has an unsupported format.
    """
    assets_dir.mkdir(parents=True, exist_ok=True)
    cache: Dict[str, Optional[Path]] = {}

    def replace_match(m: re.Match) -> str:
        alt = m.group(1).strip()
        target = m.group(2).strip()
        local_img = _resolve_image_asset(
            target,
            assets_dir,
            base_url=base_url,
            base_dir=base_dir,
            fetch_remote=fetch_remote,
            cache=cache,
        )
        if local_img is not None:
            return f"![{alt}]({local_img.name})"
        return f"*[Image: {alt}]*" if alt else ""

    return _MD_IMAGE_RE.sub(replace_match, markdown)


def _typst_str(text: str) -> str:
    escaped = (
        (text or "")
        .replace("\\", "\\\\")
        .replace('"', '\\"')
        .replace("\r\n", " ")
        .replace("\n", " ")
        .strip()
    )
    return f'"{escaped}"'


def build_typst_document(
    doc: ArticleDocument,
    typst_body: str,
    *,
    font_family: str = DEFAULT_FONT_FAMILY,
    sans_font_family: str = DEFAULT_SANS_FONT_FAMILY,
    cover_image_filename: str = "",
) -> str:
    kicker = doc.site or doc.domain
    meta_parts: List[str] = []
    if doc.author:
        meta_parts.append(doc.author)
    if doc.published:
        meta_parts.append(doc.published[:10] if re.match(r"^\d{4}-\d{2}-\d{2}", doc.published) else doc.published)
    if not meta_parts and doc.domain:
        meta_parts.append(doc.domain)
    if not meta_parts:
        meta_parts.append(datetime.date.today().isoformat())
    meta_line = "  ·  ".join(meta_parts)

    short_title = doc.title if len(doc.title) <= 58 else doc.title[:55].rstrip() + "…"
    header_right = doc.domain or doc.site or ""
    show_desc = (
        doc.description
        and len(doc.description) <= 280
        and doc.description.casefold() != doc.title.casefold()
    )

    cover_image_block = ""
    if cover_image_filename:
        cover_image_block = f"""
  #v(1.8em)
  #align(center)[
    #box(
      radius: 2pt,
      clip: true,
      stroke: 0.35pt + luma(200),
    )[
      #image({_typst_str(cover_image_filename)}, width: 100%, height: 78mm, fit: "cover")
    ]
  ]"""

    preamble = f"""// Generated by remarkable-ctl for reMarkable e-ink reading
#let body-font = ({_typst_str(font_family)}, "Libertinus Serif")
#let sans-font = ({_typst_str(sans_font_family)}, {_typst_str(font_family)}, "Libertinus Serif")
#let mono-font = "DejaVu Sans Mono"

#let doc-title = {_typst_str(doc.title)}
#let doc-short-title = {_typst_str(short_title)}
#let doc-kicker = {_typst_str(kicker)}
#let doc-meta = {_typst_str(meta_line)}
#let doc-url = {_typst_str(doc.source_url)}
#let doc-header-right = {_typst_str(header_right)}
#let doc-desc = {_typst_str(doc.description if show_desc else "")}

// Single-pass sticky lookahead: pushes a heading to the next page when less than
// `min-follow` remains below it, without context-iteration oscillation.
#let keep-with-next(body, above: 2.6em, below: 1.25em, min-follow: 45mm) = {{
  v(above, weak: true)
  block(sticky: true, above: 0pt, below: 0pt)[
    #body
    #v(0pt)
    #box(width: 100%, height: min-follow)
  ]
  v(-min-follow - 2.05em + below)
}}

#set document(
  title: doc-title,
  author: {_typst_str(doc.author)},
)

#set page(
  width: 157mm,
  height: 210mm,
  margin: (top: 15.5mm, bottom: 16mm, left: 15mm, right: 15mm),
  fill: white,
  header: context {{
    if counter(page).get().first() > 1 {{
      set text(font: sans-font, size: 7.5pt, weight: 300, fill: luma(85))
      grid(
        columns: (1fr, auto),
        gutter: 8pt,
        align(left)[#doc-short-title],
        align(right)[#doc-header-right],
      )
      v(-4pt)
      line(length: 100%, stroke: 0.35pt + luma(180))
    }}
  }},
  footer: context {{
    if counter(page).get().first() > 1 {{
      set text(font: sans-font, size: 8pt, weight: 300, fill: luma(80))
      align(center)[#counter(page).display("1 / 1", both: true)]
    }}
  }},
)

#set text(
  font: body-font,
  size: 10.8pt,
  weight: 300,
  fill: black,
  lang: {_typst_str(doc.lang)},
  hyphenate: true,
  ligatures: true,
  discretionary-ligatures: true,
  historical-ligatures: true,
  kerning: true,
  features: (liga: 1, clig: 1, dlig: 1, hlig: 1, calt: 1),
)

#set par(
  justify: true,
  leading: 0.95em,
  spacing: 2.05em,
)

#set list(indent: 1em, body-indent: 0.6em, spacing: 1.35em)
#set enum(indent: 1em, body-indent: 0.6em, spacing: 1.35em)
#set terms(hanging-indent: 1.4em, spacing: 1.35em)

#show list: it => {{
  block(width: 100%, above: 2.05em, below: 2.15em)[
    #set par(leading: 0.64em, spacing: 0.75em)
    #it
  ]
}}

#show enum: it => {{
  block(width: 100%, above: 2.05em, below: 2.15em)[
    #set par(leading: 0.64em, spacing: 0.75em)
    #it
  ]
}}

#set table(
  inset: 6pt,
  stroke: (x: none, y: 0.35pt + luma(170)),
)

#show strong: set text(weight: 700)

#show heading.where(level: 1): it => keep-with-next(
  above: 2.8em,
  below: 1.35em,
  min-follow: 52mm,
)[
  #set text(font: body-font, size: 14.5pt, weight: 700, fill: black, hyphenate: false)
  #set par(justify: false, leading: 0.55em, spacing: 0.55em)
  #it.body
]

#show heading.where(level: 2): it => keep-with-next(
  above: 2.6em,
  below: 1.25em,
  min-follow: 50mm,
)[
  #set text(font: body-font, size: 12.5pt, weight: 700, fill: black, hyphenate: false)
  #set par(justify: false, leading: 0.55em, spacing: 0.55em)
  #it.body
]

#show heading.where(level: 3): it => keep-with-next(
  above: 2.4em,
  below: 1.15em,
  min-follow: 36mm,
)[
  #set text(font: sans-font, size: 11pt, weight: 500, fill: luma(20), hyphenate: false)
  #set par(justify: false, leading: 0.55em, spacing: 0.55em)
  #it.body
]

#show heading.where(level: 4): it => keep-with-next(
  above: 2.1em,
  below: 0.95em,
  min-follow: 30mm,
)[
  #set text(font: sans-font, size: 10pt, weight: 500, fill: luma(40), hyphenate: false)
  #set par(justify: false, leading: 0.55em, spacing: 0.55em)
  #it.body
]

#show quote.where(block: true): it => {{
  block(
    width: 100%,
    above: 2.35em,
    below: 2.35em,
    inset: (left: 13pt, right: 10pt, top: 8pt, bottom: 8pt),
    stroke: (left: 1.6pt + luma(80)),
  )[
    #set text(style: "italic", fill: luma(30))
    #set par(justify: true, leading: 0.88em, spacing: 1.4em)
    #it.body
  ]
}}

#show raw.where(block: true): it => {{
  block(
    width: 100%,
    above: 2.35em,
    below: 2.35em,
    breakable: true,
    fill: luma(244),
    stroke: 0.4pt + luma(195),
    radius: 2pt,
    inset: (x: 12pt, y: 11pt),
  )[
    #set text(font: mono-font, size: 8.3pt, weight: 400, fill: black)
    #set par(justify: false, leading: 0.68em, spacing: 0.68em)
    #it
  ]
}}

#show raw.where(block: false): it => box(
  fill: luma(244),
  inset: (x: 3pt, y: 0pt),
  outset: (y: 2pt),
  radius: 1.5pt,
)[#text(font: mono-font, size: 8.8pt, weight: 400, it)]

#show link: it => underline(stroke: 0.4pt + luma(110), offset: 1.6pt, it)

#show image: it => align(center, block(breakable: false, it))

#show figure.where(kind: image): it => {{
  block(width: 100%, above: 2.2em, below: 2.2em)[
    #align(center)[
      #it.body
      #if it.caption != none {{
        v(0.45em)
        text(font: sans-font, size: 8.5pt, style: "italic", fill: luma(70))[#it.caption.body]
      }}
    ]
  ]
}}

#show figure.where(kind: table): it => {{
  block(breakable: true, width: 100%, above: 2.2em, below: 2.2em)[
    #set text(size: 9.2pt)
    #set par(leading: 0.65em, spacing: 0.65em)
    #it.body
  ]
}}

#let horizontalrule = align(center, v(1.6em) + line(length: 45%, stroke: 0.45pt + luma(140)) + v(1.6em))
#let horizontalRule = horizontalrule
#let divider() = horizontalrule

// Dedicated title / cover page (no delimiter line, no header/footer)
#block(width: 100%, height: 100%)[
  #set par(justify: false, leading: 0.55em, spacing: 0.55em)
  #v(1.2em)
  #if doc-kicker != "" {{
    text(font: sans-font, size: 9pt, weight: 500, tracking: 0.08em, fill: luma(75))[#upper(doc-kicker)]
    v(0.75em)
  }}
  #par(justify: false, leading: 0.65em)[
    #text(font: body-font, size: 24pt, weight: 700, fill: black, hyphenate: false)[#doc-title]
  ]
  #if doc-desc != "" {{
    v(0.95em)
    par(justify: false, leading: 0.65em)[
      #text(font: body-font, size: 12pt, style: "italic", fill: luma(45), hyphenate: false)[#doc-desc]
    ]
  }}{cover_image_block}
  #v(1fr)
  #par(justify: false, leading: 0.72em)[
    #text(font: sans-font, size: 9.2pt, weight: 300, fill: luma(55))[#doc-meta]
    #if doc-url != "" {{
      linebreak()
      text(font: sans-font, size: 7.8pt, weight: 300, fill: luma(100))[#doc-url]
    }}
  ]
]
#pagebreak()

"""
    return preamble + typst_body + "\n"


def render_article_to_pdf(
    doc: ArticleDocument,
    out_pdf: Path,
    *,
    cfg: Optional[RemarkableConfig] = None,
    base_dir: Optional[Path] = None,
    fetch_remote_images: bool = True,
) -> Path:
    cfg = cfg or load_config()
    bins = get_bins()

    with tempfile.TemporaryDirectory(prefix="remarkable-pdf-") as tmp_str:
        tmp_dir = Path(tmp_str)
        cover_image_filename = ""
        if doc.image_url:
            cover_path = _resolve_image_asset(
                doc.image_url,
                tmp_dir,
                base_url=doc.source_url,
                base_dir=base_dir,
                fetch_remote=fetch_remote_images,
            )
            if cover_path is not None:
                cover_image_filename = cover_path.name

        prepared_md = prepare_markdown_images(
            doc.markdown,
            tmp_dir,
            base_url=doc.source_url,
            base_dir=base_dir,
            fetch_remote=fetch_remote_images,
        )
        md_file = tmp_dir / "article.md"
        md_file.write_text(prepared_md, encoding="utf-8")

        pandoc_cmd = [
            bins["pandoc"],
            "--from=markdown+tex_math_dollars+strikeout+task_lists+pipe_tables+fenced_code_blocks-raw_tex-raw_html",
            "--to=typst",
            "--no-highlight",
            "--wrap=none",
            str(md_file),
        ]
        try:
            p_res = subprocess.run(
                pandoc_cmd,
                capture_output=True,
                text=True,
                timeout=30.0,
                check=False,
            )
        except FileNotFoundError as exc:
            raise RemarkableError(f"pandoc binary not found: {bins['pandoc']}") from exc

        if p_res.returncode != 0:
            err = (p_res.stderr or p_res.stdout or f"exit status {p_res.returncode}").strip()
            raise RemarkableError(f"pandoc Markdown->Typst conversion failed: {err}")

        typst_source = build_typst_document(
            doc,
            p_res.stdout,
            font_family=cfg.font_family,
            sans_font_family=cfg.sans_font_family,
            cover_image_filename=cover_image_filename,
        )
        typ_file = tmp_dir / "article.typ"
        typ_file.write_text(typst_source, encoding="utf-8")

        out_pdf.parent.mkdir(parents=True, exist_ok=True)
        typst_cmd = [bins["typst"], "compile", "--root", str(tmp_dir)]
        if bins["font_path"]:
            typst_cmd.extend(["--font-path", bins["font_path"]])
        typst_cmd.extend([str(typ_file), str(out_pdf)])

        try:
            t_res = subprocess.run(
                typst_cmd,
                capture_output=True,
                text=True,
                timeout=45.0,
                check=False,
            )
        except FileNotFoundError as exc:
            raise RemarkableError(f"typst binary not found: {bins['typst']}") from exc

        if t_res.returncode != 0:
            err = (t_res.stderr or t_res.stdout or f"exit status {t_res.returncode}").strip()
            raise RemarkableError(f"typst PDF compilation failed: {err}")

        if not out_pdf.is_file() or out_pdf.stat().st_size == 0:
            raise RemarkableError("typst produced an empty PDF file")

    return out_pdf


def upload_local_file(
    local_file: Path,
    remote_dir: str,
    *,
    force: bool = False,
    content_only: bool = False,
    coverpage: Optional[str] = None,
    contrast: Optional[str] = None,
) -> Dict[str, Any]:
    if not local_file.is_file():
        raise RemarkableError(f"Local file not found: {local_file}")

    ext = local_file.suffix.lower()
    if ext in (".md", ".markdown"):
        raise RemarkableError(
            f"{local_file.name} is a Markdown file; use 'remarkable-ctl send-md' to render it to PDF first."
        )
    if ext not in (".pdf", ".epub"):
        raise RemarkableError(f"Unsupported file type '{ext or '(none)'}': reMarkable accepts .pdf and .epub files.")

    if force and content_only:
        raise RemarkableError("--force and --content-only cannot be used together.")

    target_dir = ensure_remote_dir(remote_dir)
    rmapi_args: List[str] = ["put"]
    if force:
        rmapi_args.append("--force")
    if content_only:
        rmapi_args.append("--content-only")
    if coverpage is not None:
        rmapi_args.extend(["--coverpage", str(coverpage)])
    if contrast is not None:
        rmapi_args.extend(["--contrast", str(contrast)])
    rmapi_args.append(str(local_file))
    if target_dir != "/":
        rmapi_args.append(target_dir)

    res = run_rmapi(rmapi_args, timeout=120.0)
    if res.returncode != 0:
        err = _extract_rmapi_error(res)
        raise RemarkableError(f"Upload failed: {err}")

    doc_name = local_file.stem
    remote_path = posixpath.join(target_dir, doc_name)
    return {
        "ok": True,
        "file": str(local_file),
        "name": doc_name,
        "remote_dir": target_dir,
        "remote_path": remote_path,
    }


def _emit(payload: Dict[str, Any], human_text: str, as_json: bool) -> None:
    if as_json:
        print(json.dumps(payload, indent=2, ensure_ascii=False))
    elif human_text:
        print(human_text)


# ---------------------------------------------------------------------------
# Subcommand handlers
# ---------------------------------------------------------------------------

def cmd_status(args: argparse.Namespace, cfg: RemarkableConfig) -> int:
    rm_cfg = resolve_rmapi_config_path()
    authenticated = has_rmapi_credentials(rm_cfg)
    reachable = False
    root_count: Optional[int] = None
    error = ""
    hint = ""

    if not authenticated:
        hint = (
            f"Run 'remarkable-ctl auth' (or 'rmapi') and enter a one-time code from "
            f"{PAIRING_URL}"
        )
    else:
        res = run_rmapi(["ls", "/"], json_output=True, timeout=20.0)
        if res.returncode == 0:
            reachable = True
            try:
                nodes = _parse_json_stdout(res.stdout)
                if isinstance(nodes, list):
                    root_count = len(nodes)
            except (ValueError, json.JSONDecodeError):
                root_count = None
        else:
            error = _extract_rmapi_error(res)

    payload: Dict[str, Any] = {
        "authenticated": authenticated,
        "reachable": reachable,
        "rmapi_config": str(rm_cfg),
        "reading_dir": cfg.reading_dir,
        "inbox_dir": cfg.inbox_dir,
        "download_dir": str(cfg.download_dir),
        "font_family": cfg.font_family,
        "sans_font_family": cfg.sans_font_family,
        "root_entries": root_count,
        "error": error,
        "hint": hint,
    }

    lines = [
        f"Authenticated: {'yes' if authenticated else 'no'} ({rm_cfg})",
        f"Cloud reachable: {'yes' if reachable else 'no'}"
        + (f" ({root_count} items at /)" if root_count is not None else ""),
        f"Reading dir: {cfg.reading_dir}",
        f"Inbox dir: {cfg.inbox_dir}",
        f"Download dir: {cfg.download_dir}",
        f"Fonts: {cfg.font_family} / {cfg.sans_font_family}",
    ]
    if error:
        lines.append(f"Error: {error}")
    if hint:
        lines.append(f"Setup: {hint}")

    _emit(payload, "\n".join(lines), args.json)
    return 0 if (authenticated and reachable) else 1


def cmd_ls(args: argparse.Namespace, _cfg: RemarkableConfig) -> int:
    require_auth()
    remote_dir = normalize_remote_dir(args.remote_dir)
    res = run_rmapi(["ls", remote_dir], json_output=True)
    if res.returncode != 0:
        raise RemarkableError(f"Failed to list {remote_dir}: {_extract_rmapi_error(res)}")
    raw_nodes = _parse_json_stdout(res.stdout)
    if not isinstance(raw_nodes, list):
        raw_nodes = []
    entries = normalize_rmapi_nodes(raw_nodes, base_dir=remote_dir)
    payload = {"dir": remote_dir, "count": len(entries), "entries": entries}
    human = "\n".join(
        f"[{'d' if e['type'] == 'dir' else 'f'}]\t{e['path']}"
        for e in entries
    )
    _emit(payload, human, args.json)
    return 0


def cmd_find(args: argparse.Namespace, _cfg: RemarkableConfig) -> int:
    require_auth()
    start_dir = normalize_remote_dir(args.dir)
    pattern = args.pattern or ""
    regex: Optional[re.Pattern] = None
    if pattern:
        try:
            regex = re.compile(pattern, re.IGNORECASE if args.ignore_case else 0)
        except re.error as exc:
            raise RemarkableError(f"Invalid regex '{pattern}': {exc}") from exc

    res = run_rmapi(["find", "/"], json_output=True)
    if res.returncode != 0:
        raise RemarkableError(f"Failed to search reMarkable cloud: {_extract_rmapi_error(res)}")
    raw_nodes = _parse_json_stdout(res.stdout)
    if not isinstance(raw_nodes, list):
        raw_nodes = []
    all_entries = normalize_rmapi_nodes(raw_nodes)

    if start_dir != "/":
        dir_exists = any(e["type"] == "dir" and e["path"] == start_dir for e in all_entries)
        if not dir_exists:
            raise RemarkableError(f"Remote directory does not exist: {start_dir}")

    required_tags = list(args.tag or [])
    matched: List[Dict[str, Any]] = []
    for entry in all_entries:
        path = entry["path"]
        if start_dir != "/":
            if path != start_dir and not path.startswith(start_dir + "/"):
                continue
        if args.starred and not entry["starred"]:
            continue
        if required_tags:
            entry_tags = set(entry["tags"])
            if not any(t in entry_tags for t in required_tags):
                continue
        if regex is not None and not regex.search(path):
            continue
        matched.append(entry)

    payload = {
        "dir": start_dir,
        "pattern": pattern,
        "tags": required_tags,
        "starred": bool(args.starred),
        "count": len(matched),
        "entries": matched,
    }
    human = "\n".join(
        f"[{'d' if e['type'] == 'dir' else 'f'}] {e['path']}"
        for e in matched
    )
    _emit(payload, human, args.json)
    return 0


def cmd_mkdir(args: argparse.Namespace, _cfg: RemarkableConfig) -> int:
    norm = ensure_remote_dir(args.remote_dir)
    payload = {"ok": True, "remote_dir": norm}
    _emit(payload, f"Ensured remote directory: {norm}", args.json)
    return 0


def cmd_put(args: argparse.Namespace, cfg: RemarkableConfig) -> int:
    remote_dir = args.remote_dir or cfg.inbox_dir
    result = upload_local_file(
        Path(os.path.expanduser(args.file)),
        remote_dir,
        force=args.force,
        content_only=args.content_only,
        coverpage=args.coverpage,
        contrast=args.contrast,
    )
    _emit(
        result,
        f"Uploaded {Path(result['file']).name} -> {result['remote_path']}",
        args.json,
    )
    return 0


def cmd_get(args: argparse.Namespace, cfg: RemarkableConfig) -> int:
    require_auth()
    remote_path = normalize_remote_dir(args.remote_path)
    out_dir = Path(os.path.expanduser(args.output_dir)) if args.output_dir else cfg.download_dir
    out_dir.mkdir(parents=True, exist_ok=True)

    before = {p.name: p.stat().st_mtime_ns for p in out_dir.iterdir() if p.is_file()}
    subcmd = "geta" if args.annotations else "get"
    res = run_rmapi([subcmd, remote_path], cwd=out_dir, timeout=120.0)
    if res.returncode != 0:
        raise RemarkableError(f"Download failed for {remote_path}: {_extract_rmapi_error(res)}")

    after_files: List[Path] = []
    for p in out_dir.iterdir():
        if not p.is_file():
            continue
        prev = before.get(p.name)
        if prev is None or p.stat().st_mtime_ns != prev:
            after_files.append(p)
    after_files.sort(key=lambda p: p.stat().st_mtime_ns, reverse=True)

    doc_base = posixpath.basename(remote_path)
    primary: Optional[Path] = None
    if args.annotations:
        expected_pdf = out_dir / f"{doc_base}-annotations.pdf"
        if expected_pdf.is_file():
            primary = expected_pdf
    else:
        expected_rmdoc = out_dir / f"{doc_base}.rmdoc"
        if expected_rmdoc.is_file():
            primary = expected_rmdoc
    if primary is None and after_files:
        primary = after_files[0]

    payload = {
        "ok": True,
        "remote_path": remote_path,
        "output_dir": str(out_dir),
        "annotations": bool(args.annotations),
        "saved_path": str(primary) if primary else "",
        "files": [str(p) for p in after_files],
    }
    human = f"Downloaded {remote_path} -> {primary or out_dir}"
    _emit(payload, human, args.json)
    return 0


def _render_and_upload_article(
    doc: ArticleDocument,
    *,
    cfg: RemarkableConfig,
    remote_dir: Optional[str],
    keep_pdf: Optional[str],
    force: bool,
    content_only: bool,
    base_dir: Optional[Path] = None,
    as_json: bool = False,
) -> int:
    target_dir = normalize_remote_dir(remote_dir or cfg.reading_dir)
    filename = sanitize_filename(doc.title) + ".pdf"

    with tempfile.TemporaryDirectory(prefix="remarkable-upload-") as tmp_str:
        pdf_path = Path(tmp_str) / filename
        render_article_to_pdf(doc, pdf_path, cfg=cfg, base_dir=base_dir)

        kept_path = ""
        if keep_pdf:
            dest = Path(os.path.expanduser(keep_pdf))
            if dest.is_dir() or keep_pdf.endswith("/"):
                dest.mkdir(parents=True, exist_ok=True)
                dest = dest / filename
            else:
                dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(pdf_path, dest)
            kept_path = str(dest)

        upload_info = upload_local_file(
            pdf_path,
            target_dir,
            force=force,
            content_only=content_only,
        )

    payload = {
        "ok": True,
        "title": doc.title,
        "author": doc.author,
        "published": doc.published,
        "source_url": doc.source_url,
        "remote_dir": upload_info["remote_dir"],
        "remote_path": upload_info["remote_path"],
        "kept_pdf": kept_path,
    }
    human_lines = [
        f"Sent '{doc.title}' -> {upload_info['remote_path']}",
    ]
    if doc.source_url:
        human_lines.append(f"Source: {doc.source_url}")
    if kept_path:
        human_lines.append(f"Saved PDF: {kept_path}")
    _emit(payload, "\n".join(human_lines), as_json)
    return 0


def cmd_send_url(args: argparse.Namespace, cfg: RemarkableConfig) -> int:
    doc = extract_url_with_fallback(
        args.url,
        via_browser=bool(args.via_browser),
        allow_browser_fallback=not bool(args.no_browser),
        browser=args.browser,
    )
    if args.title:
        doc.title = args.title.strip()
    return _render_and_upload_article(
        doc,
        cfg=cfg,
        remote_dir=args.dir,
        keep_pdf=args.keep_pdf,
        force=args.force,
        content_only=args.content_only,
        as_json=args.json,
    )


def cmd_send_md(args: argparse.Namespace, cfg: RemarkableConfig) -> int:
    md_path = Path(os.path.expanduser(args.file)).resolve()
    doc = load_markdown_file(md_path, title_override=args.title)
    return _render_and_upload_article(
        doc,
        cfg=cfg,
        remote_dir=args.dir,
        keep_pdf=args.keep_pdf,
        force=args.force,
        content_only=args.content_only,
        base_dir=md_path.parent,
        as_json=args.json,
    )


def cmd_browser_tab(args: argparse.Namespace, _cfg: RemarkableConfig) -> int:
    tab = get_browser_active_tab(browser=args.browser)
    if tab is None or not tab.get("found"):
        payload = {
            "found": False,
            "connected": bool(tab.get("connected")) if tab else False,
            "browser": tab.get("browser", "") if tab else "",
            "browser_name": tab.get("browser_name", "") if tab else "",
            "url": tab.get("url", "") if tab else "",
            "title": tab.get("title", "") if tab else "",
        }
        _emit(payload, "", args.json)
        return 1
    payload = {
        "found": True,
        "connected": True,
        "browser": tab["browser"],
        "browser_name": tab["browser_name"],
        "url": tab["url"],
        "title": tab["title"],
        "tab_id": tab.get("tab_id"),
    }
    _emit(payload, tab["url"], args.json)
    return 0


def cmd_send_browser(args: argparse.Namespace, cfg: RemarkableConfig) -> int:
    explicit_url: Optional[str] = args.url.strip() if args.url else None
    doc: Optional[ArticleDocument] = None

    if explicit_url:
        if not is_http_url(explicit_url):
            raise RemarkableError(f"Not a valid http(s):// URL: {explicit_url}")
        doc = extract_url_with_fallback(
            explicit_url,
            via_browser=True,
            allow_browser_fallback=True,
            browser=args.browser,
        )
    else:
        tab = get_browser_active_tab(browser=args.browser)
        if tab and tab.get("found"):
            doc = extract_browser_active_tab(browser=args.browser)

    if doc is None:
        clip = read_clipboard_url()
        fallback_url: Optional[str] = None
        if args.desktop:
            fallback_url = prompt_url_rofi(suggested_url=clip)
            if not fallback_url:
                return 0
        elif clip:
            fallback_url = clip
        elif sys.stdin.isatty():
            try:
                entered = input("No active browser webpage. Enter URL: ").strip()
            except EOFError:
                entered = ""
            fallback_url = entered or None

        if not fallback_url:
            raise RemarkableError(
                "No connected browser has an active HTTP(S) page and no URL was provided.",
                hint="Open a webpage in Zen/Helium with NixOS Integration enabled, or pass a URL to 'remarkable-ctl send-url <url>'.",
            )
        if not is_http_url(fallback_url):
            raise RemarkableError(f"Not a valid http(s):// URL: {fallback_url}")
        doc = extract_url_with_fallback(
            fallback_url,
            allow_browser_fallback=True,
            browser=args.browser,
        )

    if args.title:
        doc.title = args.title.strip()
    return _render_and_upload_article(
        doc,
        cfg=cfg,
        remote_dir=args.dir,
        keep_pdf=args.keep_pdf,
        force=args.force,
        content_only=args.content_only,
        as_json=args.json,
    )


def cmd_send_article(args: argparse.Namespace, cfg: RemarkableConfig) -> int:
    if args.stdin or args.file == "-":
        raw_text = sys.stdin.read()
    elif args.file:
        article_path = Path(os.path.expanduser(args.file)).resolve()
        if not article_path.is_file():
            raise RemarkableError(f"Article JSON file not found: {article_path}")
        raw_text = article_path.read_text(encoding="utf-8")
    else:
        raise RemarkableError("Provide an article JSON file path or pass --stdin.")

    try:
        parsed = json.loads(raw_text)
    except json.JSONDecodeError as exc:
        raise RemarkableError(f"Invalid article JSON input: {exc}") from exc
    if not isinstance(parsed, dict):
        raise RemarkableError("Article JSON input must be an object.")

    doc = article_from_extracted_payload(parsed)
    if args.title:
        doc.title = args.title.strip()

    target_dir = normalize_remote_dir(args.dir or cfg.reading_dir)
    if args.notify:
        _notify_desktop(
            "Sending to reMarkable",
            f"Typesetting & uploading '{doc.title}' -> {target_dir}...",
            urgency="low",
            timeout_ms=30000,
            sync_tag="remarkable-send",
            transient=True,
        )

    try:
        rc = _render_and_upload_article(
            doc,
            cfg=cfg,
            remote_dir=target_dir,
            keep_pdf=args.keep_pdf,
            force=args.force,
            content_only=args.content_only,
            as_json=args.json,
        )
    except RemarkableError as exc:
        if args.notify:
            detail = str(exc) + (f"\n{exc.hint}" if exc.hint else "")
            _notify_desktop(
                "reMarkable Send Failed",
                detail,
                urgency="critical",
                timeout_ms=9000,
                sync_tag="remarkable-send",
            )
        raise

    if args.notify:
        remote_path = posixpath.join(target_dir, sanitize_filename(doc.title))
        _notify_desktop(
            "Sent to reMarkable",
            f"{doc.title}\n{remote_path}",
            urgency="normal",
            timeout_ms=6000,
            sync_tag="remarkable-send",
        )
    return rc


def cmd_render_md(args: argparse.Namespace, cfg: RemarkableConfig) -> int:
    md_path = Path(os.path.expanduser(args.file)).resolve()
    doc = load_markdown_file(md_path, title_override=args.title)
    if args.url:
        doc.source_url = args.url.strip()
        if is_http_url(doc.source_url):
            doc.domain = urllib.parse.urlparse(doc.source_url).netloc.removeprefix("www.")
    if args.author:
        doc.author = args.author.strip()
    if args.date:
        doc.published = args.date.strip()
    out_pdf = Path(os.path.expanduser(args.output))
    render_article_to_pdf(
        doc,
        out_pdf,
        cfg=cfg,
        base_dir=md_path.parent,
        fetch_remote_images=not args.no_images,
    )
    payload = {"ok": True, "title": doc.title, "output": str(out_pdf)}
    _emit(payload, f"Rendered '{doc.title}' -> {out_pdf}", args.json)
    return 0


def cmd_auth(_args: argparse.Namespace, _cfg: RemarkableConfig) -> int:
    bins = get_bins()
    cfg_file = resolve_rmapi_config_path()
    print("reMarkable Cloud Pairing")
    print(f"1. Open: {PAIRING_URL}")
    print("2. Sign in and copy your 8-character one-time device code.")
    print(f"3. Paste it below (credentials are stored in {cfg_file}).\n")
    try:
        res = subprocess.run([bins["rmapi"], "ls", "/"], check=False)
    except FileNotFoundError as exc:
        raise RemarkableError(f"rmapi binary not found: {bins['rmapi']}") from exc
    if res.returncode == 0 and has_rmapi_credentials(cfg_file):
        print(f"\nAuthenticated successfully! Credentials stored in {cfg_file}")
        return 0
    return res.returncode or 1


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="remarkable-ctl",
        description="Unified CLI for reMarkable Cloud sync (rmapi) and Reforma 1969 article-to-PDF delivery.",
    )
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_status = sub.add_parser("status", help="Check rmapi authentication, cloud reachability, and defaults.")
    p_status.add_argument("--json", action="store_true", help="Output structured JSON.")

    p_ls = sub.add_parser("ls", help="List remote directory contents.")
    p_ls.add_argument("remote_dir", nargs="?", default="/", help="Remote directory (default: /).")
    p_ls.add_argument("--json", action="store_true", help="Output structured JSON.")

    p_find = sub.add_parser("find", help="Search remote files and folders recursively.")
    p_find.add_argument("dir", nargs="?", default="/", help="Starting remote directory (default: /).")
    p_find.add_argument("pattern", nargs="?", default="", help="Optional regex pattern.")
    p_find.add_argument("--tag", action="append", default=[], help="Filter by tag (repeatable).")
    p_find.add_argument("--starred", action="store_true", help="Only show starred items.")
    p_find.add_argument("-i", "--ignore-case", action="store_true", help="Case-insensitive regex.")
    p_find.add_argument("--json", action="store_true", help="Output structured JSON.")

    p_mkdir = sub.add_parser("mkdir", help="Idempotently create a remote folder (and parents).")
    p_mkdir.add_argument("remote_dir", help="Remote directory path (e.g. /Reading/Tech).")
    p_mkdir.add_argument("--json", action="store_true", help="Output structured JSON.")

    p_put = sub.add_parser("put", help="Upload a local PDF or EPUB to reMarkable Cloud.")
    p_put.add_argument("file", help="Local PDF or EPUB file path.")
    p_put.add_argument("remote_dir", nargs="?", default=None, help="Destination remote directory (default: inboxDir).")
    p_put.add_argument("--force", action="store_true", help="Overwrite existing document.")
    p_put.add_argument("--content-only", action="store_true", help="Replace PDF content while keeping annotations.")
    p_put.add_argument("--coverpage", choices=["0", "1"], default=None, help="Coverpage setting (0 or 1).")
    p_put.add_argument("--contrast", choices=["fullpage", "off", "adaptive"], default=None, help="Contrast filter.")
    p_put.add_argument("--json", action="store_true", help="Output structured JSON.")

    p_get = sub.add_parser("get", help="Download a document from reMarkable Cloud.")
    p_get.add_argument("remote_path", help="Remote document path (e.g. /Reading/Article).")
    p_get.add_argument("output_dir", nargs="?", default=None, help="Local destination directory (default: downloadDir).")
    p_get.add_argument("--annotations", action="store_true", help="Download and render PDF with annotations (rmapi geta).")
    p_get.add_argument("--json", action="store_true", help="Output structured JSON.")

    p_url = sub.add_parser("send-url", help="Extract article (with authenticated browser fallback), render Reforma 1969 PDF, and upload.")
    p_url.add_argument("url", help="Article URL (http:// or https://).")
    p_url.add_argument("--dir", default=None, help="Remote destination directory (default: readingDir).")
    p_url.add_argument("--title", default=None, help="Override document title.")
    p_url.add_argument("--keep-pdf", default=None, help="Also save the generated PDF to this local path or directory.")
    p_url.add_argument("--force", action="store_true", help="Overwrite if a document with the same title already exists.")
    p_url.add_argument("--content-only", action="store_true", help="Replace PDF content while keeping annotations.")
    p_url.add_argument("--via-browser", action="store_true", help="Extract directly via the live browser extension instead of trying bare defuddle first.")
    p_url.add_argument("--no-browser", action="store_true", help="Disable automatic browser background-tab fallback when bare defuddle fails.")
    p_url.add_argument("--browser", default=None, help="Target a specific browser (zen, firefox, helium, chromium).")
    p_url.add_argument("--json", action="store_true", help="Output structured JSON.")

    p_md = sub.add_parser("send-md", help="Render a local Markdown file to Reforma 1969 PDF and upload.")
    p_md.add_argument("file", help="Local Markdown file path.")
    p_md.add_argument("--dir", default=None, help="Remote destination directory (default: readingDir).")
    p_md.add_argument("--title", default=None, help="Override document title.")
    p_md.add_argument("--keep-pdf", default=None, help="Also save the generated PDF to this local path or directory.")
    p_md.add_argument("--force", action="store_true", help="Overwrite if a document with the same title already exists.")
    p_md.add_argument("--content-only", action="store_true", help="Replace PDF content while keeping annotations.")
    p_md.add_argument("--json", action="store_true", help="Output structured JSON.")

    p_browser = sub.add_parser("send-browser", help="Extract and send the active browser tab (using its live authenticated DOM) to reMarkable.")
    p_browser.add_argument("url", nargs="?", default=None, help="Optional explicit URL to extract via the browser.")
    p_browser.add_argument("--browser", default=None, help="Target a specific browser (zen, firefox, helium, chromium).")
    p_browser.add_argument("--dir", default=None, help="Remote destination directory (default: readingDir).")
    p_browser.add_argument("--title", default=None, help="Override document title.")
    p_browser.add_argument("--keep-pdf", default=None, help="Also save the generated PDF to this local path or directory.")
    p_browser.add_argument("--force", action="store_true", help="Overwrite if a document with the same title already exists.")
    p_browser.add_argument("--content-only", action="store_true", help="Replace PDF content while keeping annotations.")
    p_browser.add_argument("--desktop", action="store_true", help="Prompt via Rofi if no browser has an active webpage.")
    p_browser.add_argument("--json", action="store_true", help="Output structured JSON.")

    p_browser_tab = sub.add_parser("browser-tab", help="Print the currently active browser HTTP(S) tab URL via NixOS Integration.")
    p_browser_tab.add_argument("--browser", default=None, help="Target a specific browser (zen, firefox, helium, chromium).")
    p_browser_tab.add_argument("--json", action="store_true", help="Output structured JSON.")

    p_article = sub.add_parser("send-article", help="Render and upload a pre-extracted article JSON payload (e.g. from the browser extension).")
    p_article.add_argument("file", nargs="?", default=None, help="Article JSON file path (or '-' for stdin).")
    p_article.add_argument("--stdin", action="store_true", help="Read article JSON payload from stdin.")
    p_article.add_argument("--dir", default=None, help="Remote destination directory (default: readingDir).")
    p_article.add_argument("--title", default=None, help="Override document title.")
    p_article.add_argument("--keep-pdf", default=None, help="Also save the generated PDF to this local path or directory.")
    p_article.add_argument("--force", action="store_true", help="Overwrite if a document with the same title already exists.")
    p_article.add_argument("--content-only", action="store_true", help="Replace PDF content while keeping annotations.")
    p_article.add_argument("--notify", action="store_true", help="Send desktop notifications for progress and result.")
    p_article.add_argument("--json", action="store_true", help="Output structured JSON.")

    p_render = sub.add_parser("render-md", help="Render a local Markdown file to Reforma 1969 PDF without uploading.")
    p_render.add_argument("file", help="Local Markdown file path.")
    p_render.add_argument("output", help="Output PDF path.")
    p_render.add_argument("--title", default=None, help="Override document title.")
    p_render.add_argument("--url", default=None, help="Optional source URL shown in header.")
    p_render.add_argument("--author", default=None, help="Optional author override.")
    p_render.add_argument("--date", default=None, help="Optional date override.")
    p_render.add_argument("--no-images", action="store_true", help="Skip fetching remote images.")
    p_render.add_argument("--json", action="store_true", help="Output structured JSON.")

    sub.add_parser("auth", help="Launch interactive rmapi pairing flow.")

    return parser


def main(argv: Optional[List[str]] = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    cfg = load_config()
    as_json = bool(getattr(args, "json", False))

    handlers = {
        "status": cmd_status,
        "ls": cmd_ls,
        "find": cmd_find,
        "mkdir": cmd_mkdir,
        "put": cmd_put,
        "get": cmd_get,
        "send-url": cmd_send_url,
        "send-md": cmd_send_md,
        "send-browser": cmd_send_browser,
        "browser-tab": cmd_browser_tab,
        "send-article": cmd_send_article,
        "render-md": cmd_render_md,
        "auth": cmd_auth,
    }
    try:
        return handlers[args.cmd](args, cfg)
    except RemarkableError as exc:
        if as_json:
            print(
                json.dumps(
                    {"ok": False, "error": str(exc), "hint": exc.hint},
                    indent=2,
                    ensure_ascii=False,
                )
            )
        else:
            print(f"remarkable-ctl: {exc}", file=sys.stderr)
            if exc.hint:
                print(f"Hint: {exc.hint}", file=sys.stderr)
        return exc.code


if __name__ == "__main__":
    sys.exit(main())
