import argparse
import dataclasses
import fcntl
import html
import json
import os
import re
import shlex
import subprocess
import sys
import tempfile
import time
import urllib.parse
from pathlib import Path
from typing import Any, Dict, List, NamedTuple, Optional, Sequence, Tuple


DEFAULT_READING_DIR = "/Reading"
DEFAULT_INBOX_DIR = "/Inbox"
DEFAULT_DOWNLOAD_DIR = "~/Downloads/reMarkable"
CACHE_TTL_SECS = 600


def _bin(env_key: str, fallback: str) -> str:
    return os.environ.get(env_key) or fallback


def get_bins() -> Dict[str, str]:
    default_open = "/usr/bin/open" if sys.platform == "darwin" else "xdg-open"
    return {
        "ctl": _bin("ROFI_REMARKABLE_CTL", "remarkable-ctl"),
        "notify": _bin("ROFI_REMARKABLE_NOTIFY", "nixos-notify"),
        "icon_notebook": os.environ.get("ROFI_REMARKABLE_ICON_NOTEBOOK", ""),
        "icon_sending": os.environ.get("ROFI_REMARKABLE_ICON_SENDING", ""),
        "icon_confused": os.environ.get("ROFI_REMARKABLE_ICON_CONFUSED", ""),
        "icon_panicked": os.environ.get("ROFI_REMARKABLE_ICON_PANICKED", ""),
        "rofi": _bin("ROFI_REMARKABLE_ROFI", "rofi"),
        "ghostty": _bin("ROFI_REMARKABLE_GHOSTTY", "ghostty"),
        "yazi": _bin("ROFI_REMARKABLE_YAZI", "yazi"),
        "clipboard_paste": os.environ.get("ROFI_REMARKABLE_CLIPBOARD_PASTE", ""),
        "wl_paste": _bin("ROFI_REMARKABLE_WL_PASTE", "wl-paste"),
        "open": _bin("ROFI_REMARKABLE_OPEN", _bin("ROFI_REMARKABLE_XDG_OPEN", default_open)),
    }


def runtime_dir() -> Path:
    base = Path(os.environ.get("XDG_RUNTIME_DIR") or "/tmp") / "rofi-remarkable"
    base.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(base, 0o700)
    except OSError:
        pass
    return base


def cache_path() -> Path:
    return runtime_dir() / "cloud-cache.json"


def stream_state_path() -> Path:
    return runtime_dir() / "stream.json"


def _pid_is_alive(pid: int) -> bool:
    if pid <= 0:
        return False
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    except OSError:
        return False
    if sys.platform.startswith("linux"):
        stat_path = Path(f"/proc/{pid}/stat")
        try:
            stat_text = stat_path.read_text(encoding="utf-8", errors="replace")
            rparen = stat_text.rfind(")")
            if rparen != -1:
                fields = stat_text[rparen + 2:].split()
                if fields and fields[0] == "Z":
                    return False
        except OSError:
            pass
    return True


def get_active_stream() -> Optional[Dict[str, Any]]:
    sp = stream_state_path()
    if not sp.is_file():
        return None
    try:
        data = json.loads(sp.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None
    if not isinstance(data, dict):
        return None
    try:
        pid = int(data.get("pid") or 0)
    except (TypeError, ValueError):
        return None
    if not _pid_is_alive(pid):
        sp.unlink(missing_ok=True)
        return None
    return data


def _stream_transport_label(state: Dict[str, Any]) -> str:
    transport = str(state.get("transport") or "")
    if transport == "usb":
        return "USB"
    if transport == "wifi":
        return "Wi-Fi"
    host = str(state.get("host") or "")
    return host or "SSH"


def config_path() -> Path:
    base = Path(os.environ.get("XDG_CONFIG_HOME") or (Path.home() / ".config"))
    return base / "remarkable" / "config.json"


@dataclasses.dataclass
class RemarkableUIConfig:
    reading_dir: str
    inbox_dir: str
    download_dir: Path
    download_dir_display: str


def load_config() -> RemarkableUIConfig:
    raw: Dict[str, Any] = {}
    cfg_file = config_path()
    if cfg_file.is_file():
        try:
            loaded = json.loads(cfg_file.read_text(encoding="utf-8"))
            if isinstance(loaded, dict):
                raw = loaded
        except (OSError, json.JSONDecodeError):
            raw = {}

    reading_dir = str(raw.get("readingDir") or DEFAULT_READING_DIR)
    inbox_dir = str(raw.get("inboxDir") or DEFAULT_INBOX_DIR)
    dl_display = str(raw.get("downloadDir") or DEFAULT_DOWNLOAD_DIR)
    dl_path = Path(os.path.expanduser(dl_display))
    return RemarkableUIConfig(
        reading_dir=reading_dir,
        inbox_dir=inbox_dir,
        download_dir=dl_path,
        download_dir_display=dl_display,
    )


def resolve_rmapi_config_path() -> Path:
    env_cfg = os.environ.get("RMAPI_CONFIG")
    if env_cfg:
        return Path(os.path.expanduser(env_cfg))
    home_cfg = Path.home() / ".rmapi"
    if home_cfg.exists():
        return home_cfg
    xdg_base = Path(os.environ.get("XDG_CONFIG_HOME") or (Path.home() / ".config"))
    return xdg_base / "rmapi" / "rmapi.conf"


def has_rmapi_credentials() -> bool:
    p = resolve_rmapi_config_path()
    if not p.is_file():
        return False
    try:
        text = p.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return False
    return bool(re.search(r"^\s*(devicetoken|usertoken)\s*:\s*\S+", text, re.MULTILINE))


def is_http_url(url: Optional[str]) -> bool:
    if not url:
        return False
    val = url.strip()
    if not val or "\n" in val or "\r" in val:
        return False
    parsed = urllib.parse.urlparse(val)
    return parsed.scheme in ("http", "https") and bool(parsed.netloc)


def notify(
    summary: str,
    body: str = "",
    *,
    urgency: str = "normal",
    timeout_ms: int = 5000,
    sync_tag: Optional[str] = None,
    transient: bool = False,
    icon: Optional[str] = None,
) -> None:
    bins = get_bins()
    cmd = [bins["notify"], "-u", urgency, "-t", str(timeout_ms)]
    if icon in ("panicked", "sending", "confused", "notebook"):
        icon_path = bins[f"icon_{icon}"] or bins["icon_notebook"]
    elif urgency == "critical":
        icon_path = bins["icon_panicked"]
    else:
        icon_path = bins["icon_notebook"]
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


def notify_with_actions(
    summary: str,
    body: str,
    actions: Sequence[Tuple[str, str]],
    *,
    urgency: str = "normal",
    timeout_ms: int = 12000,
    sync_tag: Optional[str] = None,
) -> str:
    bins = get_bins()
    cmd = [bins["notify"], "-u", urgency, "-t", str(timeout_ms)]
    icon_path = bins["icon_panicked"] if urgency == "critical" else bins["icon_notebook"]
    if icon_path:
        cmd.extend(["-n", icon_path])
    if sync_tag:
        cmd.extend(["-h", f"string:synchronous:{sync_tag}"])
    for action_id, label in actions:
        cmd.append(f"--action={action_id}={label}")
    cmd.append("--wait")
    cmd.append(summary)
    if body:
        cmd.append(body)
    try:
        res = subprocess.run(cmd, capture_output=True, text=True, check=False)
        return res.stdout.strip()
    except OSError:
        return ""


def read_clipboard_url() -> Optional[str]:
    bins = get_bins()
    clip_cmd_str = bins["clipboard_paste"].strip()
    if clip_cmd_str:
        cmd = shlex.split(clip_cmd_str)
    elif sys.platform == "darwin":
        cmd = ["/usr/bin/pbpaste"]
    else:
        cmd = [bins["wl_paste"], "-n"]
    try:
        res = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            timeout=0.8,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if res.returncode != 0:
        return None
    val = res.stdout.strip()
    return val if is_http_url(val) else None


def run_ctl(args: Sequence[str], *, timeout: float = 120.0) -> Tuple[int, Optional[Dict[str, Any]], str]:
    bins = get_bins()
    try:
        res = subprocess.run(
            [bins["ctl"], *args],
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
    except (OSError, subprocess.SubprocessError) as exc:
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
        if parsed.get("hint"):
            err = f"{err}\n{parsed['hint']}"
    elif res.returncode != 0:
        err = (res.stderr or res.stdout or f"exit status {res.returncode}").strip()
    return res.returncode, parsed, err


def get_live_browser_tab() -> Optional[Dict[str, Any]]:
    rc, data, _err = run_ctl(["browser-tab", "--json"], timeout=5.0)
    if rc == 0 and data and data.get("found") and is_http_url(str(data.get("url") or "")):
        return data
    return None


def _ghostty_cmd(ghostty_bin: str, wm_class: str, *extra_args: str) -> List[str]:
    cmd = [ghostty_bin]
    if sys.platform != "darwin":
        cmd.append(f"--class={wm_class}")
    cmd.extend(extra_args)
    return cmd


def launch_auth_terminal() -> None:
    bins = get_bins()
    subprocess.Popen(
        _ghostty_cmd(
            bins["ghostty"],
            "ghostty.remarkable",
            "--wait-after-command=true",
            "-e",
            bins["ctl"],
            "auth",
        ),
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )


def ensure_authenticated_interactive() -> bool:
    if has_rmapi_credentials():
        return True
    action = notify_with_actions(
        "reMarkable Cloud Not Paired",
        "Pair once with a code from my.remarkable.com/device/browser/connect.",
        [("pair", "Pair reMarkable Cloud")],
        urgency="normal",
        timeout_ms=15000,
        sync_tag="remarkable-auth",
    )
    if action == "pair":
        launch_auth_terminal()
    return False


def open_in_yazi(path: Path) -> None:
    bins = get_bins()
    subprocess.Popen(
        _ghostty_cmd(bins["ghostty"], "ghostty.yazi", "-e", bins["yazi"], "--", str(path)),
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )


def open_file(path: Path) -> None:
    bins = get_bins()
    subprocess.Popen(
        [bins["open"], str(path)],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )


def pick_files_with_yazi(start_dir: Optional[Path] = None) -> List[Path]:
    bins = get_bins()
    start = start_dir or Path.home()
    fd, chooser_str = tempfile.mkstemp(prefix="yazi-pick-", dir=str(runtime_dir()))
    os.close(fd)
    chooser_path = Path(chooser_str)
    try:
        subprocess.run(
            _ghostty_cmd(
                bins["ghostty"],
                "ghostty.yazi",
                "-e",
                bins["yazi"],
                f"--chooser-file={chooser_path}",
                "--",
                str(start),
            ),
            check=False,
        )
        if not chooser_path.is_file():
            return []
        picked: List[Path] = []
        for line in chooser_path.read_text(encoding="utf-8", errors="replace").splitlines():
            candidate = line.strip()
            if candidate:
                p = Path(candidate)
                if p.is_file():
                    picked.append(p)
        return picked
    finally:
        chooser_path.unlink(missing_ok=True)


class Row(NamedTuple):
    """A row of a menu. `icon` is a name of `rofiIcons` in scriptLib.nix."""

    icon: str
    text: str
    hint: str = ""
    # `active` or `urgent`, and more words to find it by. Only for rofi
    state: str = ""
    search: str = ""

    def line(self) -> str:
        """The same as `rofi_row` prints there, for rofi or for DarwinShims."""
        icon = json.loads(os.environ.get("ROFI_REMARKABLE_ICONS") or "{}").get(self.icon) or {}
        text, hint = (" ".join(part.split()) for part in (self.text, self.hint))
        if sys.platform == "darwin":
            options = {"icon": icon.get("symbol"), "color": icon.get("color"), "hint": hint}
        else:
            options = {"glyph": icon.get("glyph"), "hint": hint, "meta": " ".join(f"{hint} {self.search}".split())}
            if self.state:
                options[self.state] = "true"
        return text + "\0" + "\x1f".join(f"{key}\x1f{value}" for key, value in options.items() if value)


class Sheet(NamedTuple):
    """A document in the view of the library."""

    path: str
    starred: bool = False

    def line(self) -> str:
        folder, _, name = self.path.rpartition("/")
        name = " ".join(name.split()) or self.path
        # Four lines of the sheet. The rest can still be searched
        title = name if len(name) <= 52 else name[:51].rstrip() + "…"
        above = ("★ " if self.starred else "") + (folder or "/")
        return f"{title}\0glyph\x1f{above}\x1fmeta\x1f{' '.join(self.path.split())}"


class _Refresh(NamedTuple):
    """The button in front of the sheets, whose glyph is where they have none."""

    glyph: str

    def line(self) -> str:
        return f"Refresh Document List\0hint\x1f{self.glyph}\x1factive\x1ftrue"


def uses_views() -> bool:
    """Whether the views of home-manager/rofi are there. DarwinShims has its own look."""
    return bool(os.environ.get("ROFI_REMARKABLE_VIEW_ARGS"))


def view_args(view: str) -> List[str]:
    try:
        res = subprocess.run([os.environ["ROFI_REMARKABLE_VIEW_ARGS"], view], capture_output=True, text=True, check=False)
    except OSError:
        return []
    return res.stdout.splitlines()


def run_menu(rows: Sequence[Any], prompt: str, **kwargs: Any) -> Optional[int]:
    """The index of the chosen row, whose text can contain anything."""
    chosen = run_rofi([row.line() for row in rows], prompt, extra_args=["-format", "i"], **kwargs)
    index = int(chosen) if chosen and chosen.isdecimal() else -1
    return index if 0 <= index < len(rows) else None


def run_rofi(
    options: List[str],
    prompt: str,
    *,
    mesg: str = "",
    placeholder: str = "Select an action...",
    width: str = "38em",
    allow_empty_list: bool = False,
    extra_args: Sequence[str] = (),
    view: str = "remarkable",
) -> Optional[str]:
    bins = get_bins()
    if uses_views():
        # It has the placeholder and the size, and a message is markup
        look = view_args(view)
        mesg = html.escape(mesg, quote=False)
    else:
        look = ["-p", prompt, "-theme-str", _theme(options, placeholder, width, allow_empty_list)]
    cmd = [bins["rofi"], "-dmenu", "-i", *look, *extra_args]
    if mesg:
        cmd.extend(["-mesg", mesg])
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


def _theme(options: Sequence[str], placeholder: str, width: str, allow_empty_list: bool) -> str:
    lines = max(1, min(len(options), 12))
    theme_parts = [
        f'entry {{ placeholder: "{placeholder}"; }}',
        f"window {{ width: {width}; }}",
    ]
    if allow_empty_list and not options:
        theme_parts.append("listview { enabled: false; }")
    else:
        theme_parts.append(f"listview {{ lines: {lines}; }}")
    return "\n".join(theme_parts)


def prompt_url(suggested_url: Optional[str] = None, *, mesg: str = "") -> Optional[str]:
    if uses_views():
        page = "No page is open in the browser • " if mesg else ""
        if suggested_url:
            return run_rofi(
                [Row("link", suggested_url).line()],
                "",
                mesg=page + "From the clipboard, or type another one",
                view="remarkable-url",
            )
        return run_rofi([], "", mesg=page + "The article becomes a PDF", view="remarkable-url-note")

    options: List[str] = []
    if suggested_url:
        options.append(suggested_url)
        if not mesg:
            mesg = "Press Enter to send clipboard URL, or paste/type another URL"
    elif not mesg:
        mesg = "Paste or type an article URL to convert to Reforma 1969 PDF"
    return run_rofi(
        options,
        "Send URL to reMarkable",
        mesg=mesg,
        placeholder="https://...",
        width="40em",
        allow_empty_list=True,
    )


# ---------------------------------------------------------------------------
# Cloud tree cache
# ---------------------------------------------------------------------------

def load_cloud_cache(*, allow_stale: bool = False) -> Optional[List[Dict[str, Any]]]:
    cp = cache_path()
    if not cp.is_file():
        return None
    try:
        data = json.loads(cp.read_text(encoding="utf-8"))
        if not isinstance(data, dict):
            return None
        ts = float(data.get("updated_at") or 0)
        entries = data.get("entries")
        if not isinstance(entries, list):
            return None
        if not allow_stale and (time.time() - ts) > CACHE_TTL_SECS:
            return None
        return entries
    except (OSError, ValueError, json.JSONDecodeError):
        return None


def save_cloud_cache(entries: List[Dict[str, Any]]) -> None:
    cp = cache_path()
    tmp = cp.with_suffix(".json.tmp")
    tmp.write_text(
        json.dumps({"updated_at": time.time(), "entries": entries}, indent=2) + "\n",
        encoding="utf-8",
    )
    try:
        os.chmod(tmp, 0o600)
    except OSError:
        pass
    tmp.replace(cp)


def fetch_cloud_entries(*, force_refresh: bool = False, quiet: bool = False) -> Optional[List[Dict[str, Any]]]:
    if not force_refresh:
        cached = load_cloud_cache(allow_stale=False)
        if cached is not None:
            return cached

    if not quiet:
        notify(
            "reMarkable Cloud",
            "Syncing remote document list...",
            urgency="low",
            timeout_ms=10000,
            sync_tag="remarkable-sync",
            transient=True,
        )

    rc, data, err = run_ctl(["find", "/", "--json"], timeout=45.0)
    if rc != 0 or not data or not isinstance(data.get("entries"), list):
        if not quiet:
            notify(
                "reMarkable Cloud Error",
                err or "Failed to fetch cloud documents.",
                urgency="critical",
                timeout_ms=8000,
                sync_tag="remarkable-sync",
            )
        return None

    entries = list(data["entries"])
    save_cloud_cache(entries)
    return entries


# ---------------------------------------------------------------------------
# Operations
# ---------------------------------------------------------------------------

def send_browser_tab_with_notifications(tab: Dict[str, Any], remote_dir: str) -> int:
    if not ensure_authenticated_interactive():
        return 2

    url = str(tab.get("url") or "")
    browser_id = str(tab.get("browser") or "").strip()
    browser_name = str(tab.get("browser_name") or browser_id.title() or "Browser").strip()
    domain = urllib.parse.urlparse(url).netloc.removeprefix("www.") or browser_name

    notify(
        "Sending to reMarkable",
        f"Extracting & uploading {browser_name} tab ({domain}) -> {remote_dir}...",
        urgency="low",
        timeout_ms=30000,
        sync_tag="remarkable-send",
        transient=True,
        icon="sending",
    )

    ctl_args = ["send-browser", "--dir", remote_dir, "--force", "--json"]
    if browser_id:
        ctl_args.extend(["--browser", browser_id])
    rc, data, err = run_ctl(ctl_args, timeout=120.0)
    if rc == 0 and data and data.get("ok"):
        title = str(data.get("title") or domain)
        rpath = str(data.get("remote_path") or remote_dir)
        notify(
            "Sent to reMarkable",
            f"{title}\n{rpath}",
            urgency="normal",
            timeout_ms=6000,
            sync_tag="remarkable-send",
            icon="sending",
        )
        return 0

    notify(
        "reMarkable Send Failed",
        err or "Could not extract or upload browser tab.",
        urgency="critical",
        timeout_ms=9000,
        sync_tag="remarkable-send",
    )
    return rc or 1


def send_url_with_notifications(url: str, remote_dir: str) -> int:
    if not is_http_url(url):
        notify(
            "reMarkable Send Failed",
            f"Not a valid HTTP(S) URL:\n{url}",
            urgency="critical",
            timeout_ms=6000,
            sync_tag="remarkable-send",
        )
        return 1

    if not ensure_authenticated_interactive():
        return 2

    domain = urllib.parse.urlparse(url).netloc.removeprefix("www.")
    notify(
        "Sending to reMarkable",
        f"Converting & uploading from {domain} -> {remote_dir}...",
        urgency="low",
        timeout_ms=30000,
        sync_tag="remarkable-send",
        transient=True,
        icon="sending",
    )

    rc, data, err = run_ctl(
        ["send-url", url, "--dir", remote_dir, "--force", "--json"],
        timeout=120.0,
    )
    if rc == 0 and data and data.get("ok"):
        title = str(data.get("title") or domain)
        rpath = str(data.get("remote_path") or remote_dir)
        notify(
            "Sent to reMarkable",
            f"{title}\n{rpath}",
            urgency="normal",
            timeout_ms=6000,
            sync_tag="remarkable-send",
            icon="sending",
        )
        return 0

    notify(
        "reMarkable Send Failed",
        err or "Could not convert or upload article.",
        urgency="critical",
        timeout_ms=9000,
        sync_tag="remarkable-send",
    )
    return rc or 1


def pick_destination_folder(cfg: RemarkableUIConfig, default_dir: str) -> Optional[str]:
    entries = load_cloud_cache(allow_stale=True)
    if entries is None:
        rc, data, _err = run_ctl(["ls", "/", "--json"], timeout=15.0)
        if rc == 0 and data and isinstance(data.get("entries"), list):
            entries = data["entries"]
        else:
            entries = []

    dirs: List[str] = []
    seen = set()
    for d in (default_dir, cfg.reading_dir, cfg.inbox_dir, "/"):
        if d and d not in seen:
            dirs.append(d)
            seen.add(d)
    for entry in entries:
        if entry.get("type") == "dir":
            p = str(entry.get("path") or "")
            if p and p not in seen:
                dirs.append(p)
                seen.add(p)

    if uses_views():
        return _pick_folder_shape(dirs, default_dir)

    rows = [Row("folder", d, "Default" if d == default_dir else "") for d in dirs]
    rows.append(Row("folder-new", "New / Custom Folder..."))

    # Not by index: a folder can be typed as well
    lines = [row.line() for row in rows]
    chosen = run_rofi(
        lines,
        "Destination Folder",
        mesg="Choose target folder on reMarkable Cloud",
        placeholder="Select folder...",
    )
    if not chosen:
        return None
    texts = [line.split("\0")[0] for line in lines]
    if chosen == texts[-1]:
        entered = run_rofi(
            [],
            "Remote Folder Path",
            mesg="Missing parent folders are created automatically",
            placeholder="/Reading/Articles",
            width="30em",
            allow_empty_list=True,
        )
        return entered.strip() if entered else None
    return dirs[texts.index(chosen)] if chosen in texts else chosen


def _pick_folder_shape(dirs: Sequence[str], default_dir: str) -> Optional[str]:
    rows = []
    for path in dirs:
        parent, _, name = path.rstrip("/").rpartition("/")
        where = "Top level" if not name else (parent or "/")
        rows.append(Row(
            "folder",
            name or "/",
            f"{where} • Default" if path == default_dir else where,
            state="active" if path == default_dir else "",
            search=path,
        ))
    rows.append(Row("folder-new", "New Folder…", state="urgent"))

    # The index, and what was typed, as that can be the path of another folder
    chosen = run_rofi(
        [row.line() for row in rows],
        "",
        mesg="Choose a folder on the reMarkable, or type the path of another one",
        extra_args=["-format", "i f"],
        view="remarkable-folders",
    )
    if not chosen:
        return None
    index, _, typed = chosen.partition(" ")
    if index.isdecimal() and int(index) < len(dirs):
        return dirs[int(index)]
    if index.isdecimal():
        entered = run_rofi([], "", mesg="Missing parent folders are created automatically", view="remarkable-folder-new")
        return entered.strip() if entered else None
    return typed.strip() or None


def cmd_send_files(cfg: RemarkableUIConfig) -> int:
    if not ensure_authenticated_interactive():
        return 2

    picked = pick_files_with_yazi()
    if not picked:
        return 0

    supported: List[Path] = []
    unsupported: List[str] = []
    for p in picked:
        if p.suffix.lower() in (".pdf", ".epub", ".md", ".markdown"):
            supported.append(p)
        else:
            unsupported.append(p.name)

    if not supported:
        notify(
            "reMarkable Upload Skipped",
            "Select .pdf, .epub, or .md files.\nUnsupported: " + ", ".join(unsupported[:4]),
            urgency="normal",
            timeout_ms=6000,
            sync_tag="remarkable-send",
            icon="confused",
        )
        return 1

    all_md = all(p.suffix.lower() in (".md", ".markdown") for p in supported)
    default_dir = cfg.reading_dir if all_md else cfg.inbox_dir
    target_dir = pick_destination_folder(cfg, default_dir)
    if not target_dir:
        return 0

    sent: List[str] = []
    failed: List[str] = []
    for idx, p in enumerate(supported, start=1):
        is_md = p.suffix.lower() in (".md", ".markdown")
        verb = "Converting & uploading" if is_md else "Uploading"
        notify(
            "Sending to reMarkable",
            f"[{idx}/{len(supported)}] {verb} {p.name} -> {target_dir}...",
            urgency="low",
            timeout_ms=25000,
            sync_tag="remarkable-send",
            transient=True,
            icon="sending",
        )
        if is_md:
            rc, _data, err = run_ctl(
                ["send-md", str(p), "--dir", target_dir, "--force", "--json"],
                timeout=120.0,
            )
        else:
            rc, _data, err = run_ctl(
                ["put", str(p), target_dir, "--force", "--json"],
                timeout=120.0,
            )
        if rc == 0:
            sent.append(p.name)
        else:
            failed.append(f"{p.name}: {err or 'failed'}")

    if sent and not failed:
        summary = f"Sent {len(sent)} file(s) to reMarkable"
        body = f"{', '.join(sent[:4])}\n-> {target_dir}"
        notify(summary, body, urgency="normal", timeout_ms=6000, sync_tag="remarkable-send", icon="sending")
        return 0

    if sent and failed:
        notify(
            "reMarkable Partial Upload",
            f"Sent {len(sent)}, failed {len(failed)}:\n" + "\n".join(failed[:3]),
            urgency="critical",
            timeout_ms=9000,
            sync_tag="remarkable-send",
        )
        return 1

    notify(
        "reMarkable Upload Failed",
        "\n".join(failed[:3]),
        urgency="critical",
        timeout_ms=9000,
        sync_tag="remarkable-send",
    )
    return 1


def cmd_browse(cfg: RemarkableUIConfig) -> int:
    if not ensure_authenticated_interactive():
        return 2

    entries = fetch_cloud_entries(force_refresh=False)
    if entries is None:
        return 1

    docs = [e for e in entries if e.get("type") == "file"]
    if not docs:
        notify(
            "reMarkable Cloud",
            "No documents found in reMarkable Cloud.",
            urgency="low",
            timeout_ms=4500,
            sync_tag="remarkable-sync",
            icon="confused",
        )
        return 0

    docs.sort(key=lambda e: str(e.get("modified_client") or ""), reverse=True)
    rows: List[Any] = [Row("refresh", "Refresh Document List")]
    if uses_views():
        glyph = json.loads(os.environ.get("ROFI_REMARKABLE_ICONS") or "{}").get("refresh", {}).get("glyph", "")
        rows = [_Refresh(glyph)]
    for doc in docs:
        if uses_views():
            rows.append(Sheet(str(doc.get("path") or doc.get("name") or ""), bool(doc.get("starred"))))
            continue
        star = "★ " if doc.get("starred") else ""
        rows.append(Row("document", star + str(doc.get("path") or doc.get("name") or "")))

    chosen = run_menu(
        rows,
        "reMarkable Library",
        mesg=f"{len(docs)} documents • Select one to download to {cfg.download_dir_display}",
        placeholder="Search reMarkable documents...",
        width="44em",
        view="remarkable-library",
    )
    if chosen is None:
        return 0
    if chosen == 0:
        if fetch_cloud_entries(force_refresh=True) is not None:
            return cmd_browse(cfg)
        return 1

    doc = docs[chosen - 1]
    remote_path = str(doc.get("path") or "")

    mode = run_menu(
        [
            Row("annotated", "Download PDF with Annotations"),
            Row("document", "Download Raw Document", ".rmdoc"),
        ],
        "Download Format",
        mesg=remote_path,
        placeholder="Choose format...",
        width="34em",
        view="remarkable-format",
    )
    if mode is None:
        return 0
    with_annotations = mode == 0

    notify(
        "Pulling from reMarkable",
        f"Downloading {remote_path}...",
        urgency="low",
        timeout_ms=30000,
        sync_tag="remarkable-pull",
        transient=True,
    )

    ctl_args = ["get", remote_path, str(cfg.download_dir), "--json"]
    if with_annotations:
        ctl_args.append("--annotations")
    rc, data, err = run_ctl(ctl_args, timeout=120.0)
    if rc != 0 or not data or not data.get("ok"):
        notify(
            "reMarkable Download Failed",
            err or f"Could not download {remote_path}",
            urgency="critical",
            timeout_ms=8000,
            sync_tag="remarkable-pull",
        )
        return rc or 1

    saved = Path(str(data.get("saved_path") or cfg.download_dir))
    action = notify_with_actions(
        "Downloaded from reMarkable",
        f"{saved.name}\n{saved.parent}",
        [("open", "Open"), ("yazi", "Show in Yazi")],
        urgency="normal",
        timeout_ms=15000,
        sync_tag="remarkable-pull",
    )
    if action == "open" and saved.is_file():
        open_file(saved)
    elif action == "yazi":
        open_in_yazi(saved if saved.exists() else cfg.download_dir)
    return 0


def cmd_refresh(cfg: RemarkableUIConfig) -> int:
    if not ensure_authenticated_interactive():
        return 2
    entries = fetch_cloud_entries(force_refresh=True)
    if entries is None:
        return 1
    n_files = sum(1 for e in entries if e.get("type") == "file")
    n_dirs = sum(1 for e in entries if e.get("type") == "dir")
    notify(
        "reMarkable Cloud Synced",
        f"Cached {n_files} documents across {n_dirs} folders.\nReading: {cfg.reading_dir} • Inbox: {cfg.inbox_dir}",
        urgency="normal",
        timeout_ms=5000,
        sync_tag="remarkable-sync",
    )
    return 0


def cmd_send_web(cfg: RemarkableUIConfig, explicit_url: Optional[str] = None) -> int:
    url = explicit_url.strip() if explicit_url else ""
    if not url:
        browser_tab = get_live_browser_tab()
        if browser_tab:
            return send_browser_tab_with_notifications(browser_tab, cfg.reading_dir)

    if not url:
        clip = read_clipboard_url()
        entered = prompt_url(
            suggested_url=clip,
            mesg=(
                "No active browser webpage • Press Enter for clipboard URL or type one"
                if clip
                else "No active browser webpage • Enter or paste an article URL"
            ),
        )
        if not entered:
            return 0
        url = entered

    return send_url_with_notifications(url, cfg.reading_dir)


def cmd_stream_start() -> int:
    bins = get_bins()
    try:
        subprocess.Popen(
            [bins["ctl"], "stream", "--notify"],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
            close_fds=True,
        )
    except OSError as exc:
        notify(
            "reMarkable Screen Share Failed",
            f"Could not launch remarkable-ctl stream: {exc}",
            urgency="critical",
            timeout_ms=8000,
            sync_tag="remarkable-stream",
        )
        return 1
    return 0


def cmd_stream_stop() -> int:
    rc, _data, err = run_ctl(["stream-stop", "--notify", "--json"], timeout=12.0)
    if rc != 0:
        notify(
            "reMarkable Screen Share Error",
            err or "Failed to stop reMarkable screen share.",
            urgency="critical",
            timeout_ms=8000,
            sync_tag="remarkable-stream",
        )
        return rc
    return 0


def cmd_menu(cfg: RemarkableUIConfig) -> int:
    paired = has_rmapi_credentials()
    stream_state = get_active_stream()
    browser_tab = get_live_browser_tab()
    clip_url = read_clipboard_url()

    actions: List[Tuple[str, Row]] = []
    # rofi has tiles with a second line, where DarwinShims has one long row
    tiles = uses_views()

    if stream_state:
        stop = Row("screen-share-stop", "Stop Screen Share", _stream_transport_label(stream_state), state="active")
        actions.append(("stream_stop", stop))

    if not paired:
        text = "Authenticate Cloud" if tiles else "Authenticate reMarkable Cloud"
        actions.append(("auth", Row("key", text, "Pair Device", state="active")))

    if browser_tab:
        title = str(browser_tab.get("title") or "").strip()
        browser_name = str(browser_tab.get("browser_name") or "Browser").strip()
        domain = urllib.parse.urlparse(str(browser_tab["url"])).netloc.removeprefix("www.")
        label_body = title if title else domain
        if len(label_body) > 40 and not tiles:
            label_body = label_body[:37].rstrip() + "..."
        if tiles:
            actions.append(("send_browser", Row("web", f"Send {browser_name} Tab", label_body)))
        else:
            actions.append(("send_browser", Row("web", f"Send {browser_name} Tab: {label_body}")))
    elif tiles:
        actions.append(("send_browser", Row("web", "Send Browser Tab", "No page is open")))
    else:
        actions.append(("send_browser", Row("web", "Send Active Browser Tab / URL as PDF...")))

    if clip_url:
        short_clip = clip_url if len(clip_url) <= 42 else clip_url[:39] + "..."
        actions.append(("send_url", Row("link", "Send URL", f"Clipboard: {short_clip}")))
    else:
        actions.append(("send_url", Row("link", "Send URL" if tiles else "Send URL as PDF...", "Paste or type")))

    actions.append(("send_files", Row("upload", "Send Local File", "PDF, EPUB or Markdown via Yazi")))
    if tiles:
        actions.append(("browse", Row("download", "Browse Library", "Pull from reMarkable")))
    else:
        actions.append(("browse", Row("download", "Browse / Pull from reMarkable")))
    if not stream_state:
        actions.append(("stream_start", Row("screen-share", "Share Screen")))
    actions.append(("open_downloads", Row("folder", "Open Downloads Folder", cfg.download_dir_display)))
    actions.append(("refresh", Row("refresh", "Refresh Cloud Cache")))
    if paired and tiles:
        actions.append(("auth", Row("key", "Re-pair Device", "reMarkable Cloud", search="authenticate")))
    elif paired:
        actions.append(("auth", Row("key", "Re-pair / Authenticate reMarkable Cloud")))

    status_parts = [f"Cloud: {'Paired' if paired else 'Not paired'}"]
    if stream_state:
        t_lbl = _stream_transport_label(stream_state)
        if str(stream_state.get("status") or "running") == "starting":
            status_parts.append("Screen Share: Connecting...")
        else:
            status_parts.append(f"Screen Share: Active ({t_lbl})")
    status_parts.append(f"Reading: {cfg.reading_dir}")
    if paired:
        status_parts.append(f"Inbox: {cfg.inbox_dir}")
    else:
        status_parts.append("Select Authenticate to pair")
    status_mesg = " • ".join(status_parts)

    chosen = run_menu(
        [row for _, row in actions],
        "reMarkable",
        mesg=status_mesg,
        placeholder="reMarkable actions...",
        width="42em",
    )
    if chosen is None:
        return 0

    action = actions[chosen][0]
    if action == "stream_start":
        return cmd_stream_start()
    if action == "stream_stop":
        return cmd_stream_stop()
    if action == "auth":
        launch_auth_terminal()
        return 0
    if action == "send_browser":
        if browser_tab:
            return send_browser_tab_with_notifications(browser_tab, cfg.reading_dir)
        return cmd_send_web(cfg)
    if action == "send_url":
        url = prompt_url(suggested_url=clip_url)
        if not url:
            return 0
        return send_url_with_notifications(url, cfg.reading_dir)
    if action == "send_files":
        return cmd_send_files(cfg)
    if action == "browse":
        return cmd_browse(cfg)
    if action == "open_downloads":
        cfg.download_dir.mkdir(parents=True, exist_ok=True)
        open_in_yazi(cfg.download_dir)
        return 0
    if action == "refresh":
        return cmd_refresh(cfg)
    return 0


def _with_action_lock(fn) -> int:
    lock_path = runtime_dir() / "action.lock"
    with open(lock_path, "w", encoding="utf-8") as lock_file:
        try:
            fcntl.flock(lock_file.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            notify(
                "reMarkable",
                "Another reMarkable action is already running.",
                urgency="low",
                timeout_ms=3000,
                sync_tag="remarkable-status",
                transient=True,
            )
            return 0
        return fn()


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(prog="rofi-remarkable")
    sub = parser.add_subparsers(dest="cmd")

    sub.add_parser("menu")
    p_web = sub.add_parser("send-web")
    p_web.add_argument("url", nargs="?", default=None)
    sub.add_parser("send-files")
    sub.add_parser("browse")
    sub.add_parser("auth")
    sub.add_parser("refresh")
    sub.add_parser("stream")
    sub.add_parser("stop-stream")

    args = parser.parse_args(argv)
    cmd = args.cmd or "menu"
    cfg = load_config()

    if cmd == "auth":
        launch_auth_terminal()
        return 0
    if cmd == "stream":
        return cmd_stream_start()
    if cmd == "stop-stream":
        return _with_action_lock(cmd_stream_stop)
    if cmd == "send-web":
        return _with_action_lock(lambda: cmd_send_web(cfg, explicit_url=args.url))
    if cmd == "send-files":
        return _with_action_lock(lambda: cmd_send_files(cfg))
    if cmd == "browse":
        return _with_action_lock(lambda: cmd_browse(cfg))
    if cmd == "refresh":
        return _with_action_lock(lambda: cmd_refresh(cfg))
    return _with_action_lock(lambda: cmd_menu(cfg))


if __name__ == "__main__":
    sys.exit(main())
