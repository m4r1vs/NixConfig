import argparse
import dataclasses
import datetime
import json
import os
import re
import shlex
import signal
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
from pathlib import Path
from typing import Any, Callable, Dict, List, NamedTuple, Optional, Sequence, Tuple

import shell_menu
from shell_menu import Answer, Menu, Sending, row


DEFAULT_READING_DIR = "/Reading"
DEFAULT_INBOX_DIR = "/Inbox"
DEFAULT_DOWNLOAD_DIR = "~/Downloads/reMarkable"
CACHE_TTL_SECS = 600
BUSY = "Another reMarkable action is already running"


def uses_shell() -> bool:
    """Whether the menu is in the window of wayland-shell, or in DarwinShims, which plays rofi."""
    return bool(os.environ.get("ROFI_REMARKABLE_MENU"))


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
        # Opens the menu, as `scripts.menu NAME ARGUMENTS…`
        "menu": _bin("ROFI_REMARKABLE_MENU", "menu"),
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
    value: Optional[int] = None,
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
    if value is not None:
        cmd.extend(["-h", f"int:value:{value}"])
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


# The cloud counts requests, and two uploads would write the same list of documents
_cloud = threading.Lock()


def run_until(cmd: Sequence[str], timeout: float, stop: threading.Event) -> subprocess.CompletedProcess:
    """`subprocess.run`, but `stop` ends it, and what it has started as well: ctl waits for rmapi."""
    end = time.monotonic() + timeout
    with subprocess.Popen(
        cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, start_new_session=True,
    ) as process:
        while True:
            late = time.monotonic() > end
            if late or stop.is_set():
                for sign in (signal.SIGTERM, signal.SIGKILL):
                    try:
                        os.killpg(process.pid, sign)
                        process.communicate(timeout=2.0)
                    except ProcessLookupError:
                        break
                    except subprocess.TimeoutExpired:
                        pass
                raise subprocess.TimeoutExpired(cmd, timeout) if late else InterruptedError("Not needed any more")
            try:
                out, err = process.communicate(timeout=0.05)
                return subprocess.CompletedProcess(cmd, process.returncode, out, err)
            except subprocess.TimeoutExpired:
                pass


# What `remarkable-ctl --progress` calls its steps
STEPS = {
    "read": "Reading the page…",
    "typeset": "Typesetting…",
    "connect": "Connecting to the cloud…",
    "upload": "Sending…",
    "file": "The cloud files it…",
    "download": "Downloading…",
    "convert": "Making a PDF…",
}


def run_and_watch(cmd: Sequence[str], timeout: float, sending: Sending) -> subprocess.CompletedProcess:
    """It says on its second output how far it is, in lines that begin with `progress`."""
    # A group of its own, as the program that it starts has to end with it
    ctl = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, errors="replace", start_new_session=True)

    def end() -> None:
        if ctl.poll() is None:
            try:
                os.killpg(ctl.pid, signal.SIGTERM)
            except OSError:
                pass

    sending.stopper(end)
    limit = threading.Timer(timeout, end)
    limit.start()
    said = []
    try:
        assert ctl.stdout is not None and ctl.stderr is not None
        with ctl.stdout, ctl.stderr:
            for line in ctl.stderr:
                if not line.startswith("progress "):
                    said.append(line)
                    continue
                try:
                    now = json.loads(line.removeprefix("progress "))
                    step = str(now["step"])
                except (ValueError, KeyError, TypeError):
                    continue
                sending.update(says=STEPS.get(step, step), sent=now.get("sent"), total=now.get("total"))
            output = ctl.stdout.read()
        # `end` can only reach it until then
        return subprocess.CompletedProcess(cmd, ctl.wait(), output, "".join(said))
    finally:
        limit.cancel()


def run_ctl(
    args: Sequence[str], *, timeout: float = 120.0, stop: Optional[threading.Event] = None, sending: Optional[Sending] = None,
) -> Tuple[int, Optional[Dict[str, Any]], str]:
    """`stop` is for what others do not have to wait for. `sending` hears how far it is."""
    bins = get_bins()
    cloud = args[0] not in ("browser-tab", "stream-stop")
    if cloud:
        _cloud.acquire()
    try:
        if sending:
            res = run_and_watch([bins["ctl"], *args, "--progress"], timeout, sending)
        else:
            res = run_until([bins["ctl"], *args], timeout, stop) if stop else subprocess.run(
                [bins["ctl"], *args],
                stdin=subprocess.DEVNULL,
                capture_output=True,
                text=True,
                timeout=timeout,
                check=False,
            )
    except subprocess.TimeoutExpired as exc:
        return 1, None, f"No answer after {timeout:.0f} seconds" if uses_shell() else str(exc)
    except InterruptedError:
        raise
    except (OSError, subprocess.SubprocessError) as exc:
        return 1, None, str(exc)
    finally:
        if cloud:
            _cloud.release()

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
    """A row of a menu in DarwinShims. `icon` is a name of `rofiIcons` in scriptLib.nix."""

    icon: str
    text: str
    hint: str = ""

    def line(self) -> str:
        """The same as `rofi_row` prints there."""
        icon = json.loads(os.environ.get("ROFI_REMARKABLE_ICONS") or "{}").get(self.icon) or {}
        text, hint = (" ".join(part.split()) for part in (self.text, self.hint))
        options = {"icon": icon.get("symbol"), "color": icon.get("color"), "hint": hint}
        return text + "\0" + "\x1f".join(f"{key}\x1f{value}" for key, value in options.items() if value)


def run_menu(rows: Sequence[Row], prompt: str, **kwargs: Any) -> Optional[int]:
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
) -> Optional[str]:
    bins = get_bins()
    cmd = [bins["rofi"], "-dmenu", "-i", "-p", prompt, "-theme-str", _theme(options, placeholder, width, allow_empty_list), *extra_args]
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


def save_cloud_cache(entries: List[Dict[str, Any]], *, updated_at: Optional[float] = None) -> None:
    cp = cache_path()
    tmp = cp.with_suffix(".json.tmp")
    tmp.write_text(
        json.dumps({"updated_at": time.time() if updated_at is None else updated_at, "entries": entries}, indent=2) + "\n",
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

    try:
        return load_cloud_entries()
    except RuntimeError as exc:
        if not quiet:
            notify(
                "reMarkable Cloud Error",
                str(exc),
                urgency="critical",
                timeout_ms=8000,
                sync_tag="remarkable-sync",
            )
        return None


def load_cloud_entries(stop: Optional[threading.Event] = None) -> List[Dict[str, Any]]:
    """All documents and folders of the cloud, or a RuntimeError that says why not."""
    rc, data, err = run_ctl(["find", "/", "--json"], timeout=45.0, stop=stop)
    if rc != 0 or not data or not isinstance(data.get("entries"), list):
        raise RuntimeError(err or "Failed to fetch cloud documents.")
    entries = list(data["entries"])
    save_cloud_cache(entries)
    return entries


def expire_cloud_cache() -> None:
    """After an upload it is still good to look at, until the next menu has a new one."""
    entries = load_cloud_cache(allow_stale=True)
    if entries is not None:
        save_cloud_cache(entries, updated_at=0.0)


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


def destination_folders(cfg: RemarkableUIConfig, default_dir: str, entries: Sequence[Dict[str, Any]]) -> List[str]:
    """The usual ones come first."""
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
    return dirs


def pick_destination_folder(cfg: RemarkableUIConfig, default_dir: str) -> Optional[str]:
    entries = load_cloud_cache(allow_stale=True)
    if entries is None:
        rc, data, _err = run_ctl(["ls", "/", "--json"], timeout=15.0)
        if rc == 0 and data and isinstance(data.get("entries"), list):
            entries = data["entries"]
        else:
            entries = []

    dirs = destination_folders(cfg, default_dir, entries)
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


def cmd_send_files(cfg: RemarkableUIConfig) -> int:
    if not ensure_authenticated_interactive():
        return 2

    picked = pick_files_with_yazi()
    if not picked:
        return 0

    supported, unsupported = sort_files(picked)
    if not supported:
        notify_skipped(unsupported)
        return 1

    target_dir = pick_destination_folder(cfg, default_folder(cfg, supported))
    if not target_dir:
        return 0
    return upload_files(supported, target_dir)


def sort_files(picked: Sequence[Path]) -> Tuple[List[Path], List[str]]:
    """Those that the tablet can read, and the names of the others."""
    supported = [p for p in picked if p.suffix.lower() in (".pdf", ".epub", ".md", ".markdown")]
    return supported, [p.name for p in picked if p not in supported]


def notify_skipped(unsupported: Sequence[str]) -> None:
    notify(
        "reMarkable Upload Skipped",
        "Select .pdf, .epub, or .md files.\nUnsupported: " + ", ".join(unsupported[:4]),
        urgency="normal",
        timeout_ms=6000,
        sync_tag="remarkable-send",
        icon="confused",
    )


def default_folder(cfg: RemarkableUIConfig, files: Sequence[Path]) -> str:
    all_md = all(p.suffix.lower() in (".md", ".markdown") for p in files)
    return cfg.reading_dir if all_md else cfg.inbox_dir


def upload_files(supported: Sequence[Path], target_dir: str, skipped: Sequence[str] = ()) -> int:
    """One after the other. `skipped` are names of files that were chosen as well."""
    left_out = f"\nSkipped: {', '.join(skipped[:4])}" if skipped else ""
    # The name of a folder can end with a space, which `put` takes from the end of a path
    put_dir = target_dir if target_dir == target_dir.rstrip() else f"{target_dir}/"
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
                ["put", str(p), put_dir, "--force", "--json"],
                timeout=120.0,
            )
        if rc == 0:
            sent.append(p.name)
        else:
            failed.append(f"{p.name}: {err or 'failed'}")

    if sent and not failed:
        summary = f"Sent {len(sent)} file(s) to reMarkable"
        body = f"{', '.join(sent[:4])}\n-> {target_dir}{left_out}"
        notify(summary, body, urgency="normal", timeout_ms=6000, sync_tag="remarkable-send", icon="sending")
        return 0

    if sent and failed:
        notify(
            "reMarkable Partial Upload",
            f"Sent {len(sent)}, failed {len(failed)}:\n" + "\n".join(failed[:3]) + left_out,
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

    docs = documents(entries)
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

    rows = [Row("refresh", "Refresh Document List")]
    for doc in docs:
        star = "★ " if doc.get("starred") else ""
        rows.append(Row("document", star + str(doc.get("path") or doc.get("name") or "")))

    chosen = run_menu(
        rows,
        "reMarkable Library",
        mesg=f"{len(docs)} documents • Select one to download to {cfg.download_dir_display}",
        placeholder="Search reMarkable documents...",
        width="44em",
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
    )
    if mode is None:
        return 0
    return download(cfg, remote_path, with_annotations=mode == 0)


def documents(entries: Sequence[Dict[str, Any]]) -> List[Dict[str, Any]]:
    """The newest first."""
    docs = [e for e in entries if e.get("type") == "file"]
    return sorted(docs, key=lambda e: str(e.get("modified_client") or ""), reverse=True)


def download(cfg: RemarkableUIConfig, remote_path: str, *, with_annotations: bool, done: Callable[[], None] = lambda: None) -> int:
    """`done` is called before the last notification, which waits for a click."""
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
    done()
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
    body, buttons = f"{saved.name}\n{saved.parent}", [("open", "Open"), ("yazi", "Show in Yazi")]
    if uses_shell():
        # Without the annotations, or nothing that could be opened
        if data.get("warning"):
            body = f"{body}\n{data['warning']}"
        if not saved.is_file():
            body, buttons = f"{remote_path}\n{cfg.download_dir}", buttons[1:]
    action = notify_with_actions(
        "Downloaded from reMarkable",
        body,
        buttons,
        urgency="normal",
        timeout_ms=15000,
        sync_tag="remarkable-pull",
    )
    if action == "open" and saved.is_file():
        open_file(saved)
    elif action == "yazi":
        open_in_yazi(saved if saved.exists() else cfg.download_dir)
    return 0


def synced(cfg: RemarkableUIConfig, entries: Sequence[Dict[str, Any]]) -> str:
    n_files = sum(1 for e in entries if e.get("type") == "file")
    n_dirs = sum(1 for e in entries if e.get("type") == "dir")
    return f"Cached {n_files} documents across {n_dirs} folders.\nReading: {cfg.reading_dir} • Inbox: {cfg.inbox_dir}"


def cmd_refresh(cfg: RemarkableUIConfig) -> int:
    if not ensure_authenticated_interactive():
        return 2
    entries = fetch_cloud_entries(force_refresh=True)
    if entries is None:
        return 1
    notify(
        "reMarkable Cloud Synced",
        synced(cfg, entries),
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
    """The one of DarwinShims. That of wayland-shell is `RemarkableMenu`."""
    paired = has_rmapi_credentials()
    stream_state = get_active_stream()
    browser_tab = get_live_browser_tab()
    clip_url = read_clipboard_url()

    actions: List[Tuple[str, Row]] = []

    if stream_state:
        stop = Row("screen-share-stop", "Stop Screen Share", _stream_transport_label(stream_state))
        actions.append(("stream_stop", stop))

    if not paired:
        actions.append(("auth", Row("key", "Authenticate reMarkable Cloud", "Pair Device")))

    if browser_tab:
        title = str(browser_tab.get("title") or "").strip()
        browser_name = str(browser_tab.get("browser_name") or "Browser").strip()
        domain = urllib.parse.urlparse(str(browser_tab["url"])).netloc.removeprefix("www.")
        label_body = title if title else domain
        if len(label_body) > 40:
            label_body = label_body[:37].rstrip() + "..."
        actions.append(("send_browser", Row("web", f"Send {browser_name} Tab: {label_body}")))
    else:
        actions.append(("send_browser", Row("web", "Send Active Browser Tab / URL as PDF...")))

    if clip_url:
        short_clip = clip_url if len(clip_url) <= 42 else clip_url[:39] + "..."
        actions.append(("send_url", Row("link", "Send URL", f"Clipboard: {short_clip}")))
    else:
        actions.append(("send_url", Row("link", "Send URL as PDF...", "Paste or type")))

    actions.append(("send_files", Row("upload", "Send Local File", "PDF, EPUB or Markdown via Yazi")))
    actions.append(("browse", Row("download", "Browse / Pull from reMarkable")))
    if not stream_state:
        actions.append(("stream_start", Row("screen-share", "Share Screen")))
    actions.append(("open_downloads", Row("folder", "Open Downloads Folder", cfg.download_dir_display)))
    actions.append(("refresh", Row("refresh", "Refresh Cloud Cache")))
    if paired:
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


# ---------------------------------------------------------------------------
# The menu, in the window of wayland-shell
# ---------------------------------------------------------------------------

def tell_sending(state: Dict[str, Any], line: str) -> None:
    """Without a window, notifications have what it would show."""
    end, title, pulls = str(state["end"]), str(state["title"]), bool(state.get("pulls"))
    names = {
        "done": "Downloaded from reMarkable" if pulls else "Sent to reMarkable",
        "failed": "reMarkable Download Failed" if pulls else "reMarkable Send Failed",
        "cancelled": "reMarkable Cancelled",
    }
    sent, total = state.get("sent"), state.get("total")
    pct = min(100, max(0, int(100 * sent / total))) if isinstance(sent, int) and isinstance(total, int) and total and not end else None
    notify(
        names.get(end, "Pulling from reMarkable" if pulls else "Sending to reMarkable"),
        f"{title}\n{line}" if line else title,
        urgency="critical" if end == "failed" else "normal" if end else "low",
        timeout_ms=6000 if end else 10000,
        sync_tag="remarkable-pull" if pulls else "remarkable-send",
        transient=not end,
        icon=None if end == "failed" else "sending",
        value=pct,
    )


def since(then: datetime.datetime, now: datetime.datetime) -> Tuple[str, str]:
    """The part of the library where a document is, and how long ago that was."""
    minutes, days = (now - then).total_seconds() / 60, (now.date() - then.date()).days
    if days <= 0:
        return "Today", "Just now" if minutes < 2 else f"{minutes:.0f} min ago" if minutes < 60 else then.strftime("%H:%M")
    if days == 1:
        return "This week", "Yesterday"
    if days < 7:
        return "This week", then.strftime("%A")
    if days < 31:
        return "This month", f"{then.day} {then.strftime('%b')}"
    return "Older", f"{then.day} {then.strftime('%b')}" if then.year == now.year else then.strftime("%b %Y")


class RemarkableMenu:
    """Its pages. What takes time runs in threads and comes back as `news`."""

    # Title and tag of what failed, as the commands without a window say it
    FAILED = {
        "refresh": ("reMarkable Cloud Error", "remarkable-sync"),
        "library": ("reMarkable Cloud Error", "remarkable-sync"),
        "stream_stop": ("reMarkable Screen Share Error", "remarkable-stream"),
    }

    def __init__(self, menu: Menu, cfg: RemarkableUIConfig) -> None:
        self.menu = menu
        self.cfg = cfg
        self.lock = action_lock()
        # The main page. `working` has what is said in a row while its action runs
        self.tab: Optional[Dict[str, Any]] = None
        self.clip_url: Optional[str] = None
        self.asking = 0
        self.tab_is_known = False
        self.wants_tab = False
        self.working: Dict[str, str] = {}
        # Of the page for a URL
        self.no_tab = False
        self.typing = False
        # The files to send, and the names of those that cannot be sent
        self.files: List[Path] = []
        self.skipped: List[str] = []
        # The library, and the document whose format is asked
        self.entries: Optional[List[Dict[str, Any]]] = None
        self.syncing = False
        self.document = ""
        # Set when an upload/download starts, so it does not wait for a background list
        self.leaving = threading.Event()
        self.sending = Sending(menu, runtime_dir(), {"accent": "secondary", "placeholder": "reMarkable", "icon": {"name": "tablet"}}, tell_sending)
        self.again: Callable[[], Optional[int]] = lambda: None

    def run(self, args: Sequence[str]) -> int:
        what = args[0] if args else ""
        code: Optional[int] = None
        if what == "send-files":
            code = self.pick_files()
        elif what == "browse":
            self.open_library()
        elif what == "send-web":
            # Nobody asked for this page if there was one in the browser
            self.open_url(no_tab=True)
        elif what == "resume" and len(args) > 1:
            state = shell_menu.take_over(runtime_dir(), args[1])
            self.files = [Path(name) for name in shell_menu.texts(state, "files")]
            self.skipped = shell_menu.texts(state, "skipped")
            self.open_folders() if self.files else self.open_main()
        elif self.sending.join():
            self.sending.show()
        else:
            self.open_main()
        pages = {
            "sending": self.on_sending,
            "main": self.on_main,
            "pair": self.on_pair,
            "url": self.on_url,
            "folders": self.on_folders,
            "folder-new": self.on_folder_new,
            "library": self.on_library,
            "format": self.on_format,
        }
        while code is None:
            answer = self.menu.wait(self.sending.wakes)
            if answer is None or answer.kind == "news" and answer.id == "sending":
                self.sending.changed() if answer else self.sending.tick()
                if self.menu.open and self.menu.page_id == "main":
                    self.show_main()
                # Nobody waits for it any more
                if answer and not self.menu.open and not self.sending.runs:
                    return 0
                continue
            if answer.kind == "closed":
                if self.sending.ours and not self.sending.finished:
                    self.sending.changed()
                    if self.sending.runs:
                        continue
                else:
                    self.sending.leave()
                return 0
            code = self.on_news(answer) if answer.kind == "news" else pages[self.menu.page_id](answer)
        return code

    def on_news(self, answer: Answer) -> Optional[int]:
        value, page = answer.value, self.menu.page_id
        if isinstance(value, InterruptedError):
            if answer.id == "library":
                self.syncing = False
            return None
        failed = str(value) if isinstance(value, Exception) else ""
        if answer.id == "clipboard":
            self.asking -= 1
            self.clip_url = None if failed else value
        elif answer.id == "tab":
            self.asking -= 1
            self.tab, self.tab_is_known = None if failed else value, True
            if self.wants_tab:
                self.wants_tab = False
                self.working.pop("send_browser", None)
                if self.tab:
                    return self.send_tab(self.tab)
                self.open_url(no_tab=True)
                return None
        elif answer.id == "library":
            self.syncing = False
            if not failed:
                self.entries = value
        else:
            self.working.pop(answer.id, None)
        if page == "main":
            self.show_main()
        elif page == "url" and answer.id == "clipboard":
            self.show_url()
        elif page == "folders" and answer.id == "library":
            self.show_folders()
        elif page == "library" and answer.id == "library":
            self.show_library()
        if failed and answer.id in self.FAILED:
            # On a page about something else it has to say what it is about
            known = page == "main" or page in ("library", "folders") and answer.id != "stream_stop"
            self.menu.error(failed if known else f"{self.FAILED[answer.id][0]}: {failed}")
        return None

    def leave(self, work: Callable[[], int]) -> Optional[int]:
        """The one action that this menu was opened for. The window goes, notifications tell the rest."""
        if not self.lock.take():
            self.menu.error(BUSY)
            return None
        self.leaving.set()
        self.menu.close()
        try:
            return work()
        finally:
            self.lock.free()

    def send_here(self, about: Dict[str, Any], work: Callable[[], Tuple[str, str]]) -> None:
        """The window stays and shows how far it is. If it is closed, that goes on in notifications."""
        def run() -> Tuple[str, str]:
            try:
                return work()
            finally:
                self.lock.free()

        self.again = lambda: self.send_here(about, work)
        if not self.lock.take():
            self.menu.error(BUSY)
            return
        if not self.sending.start(about, run):
            self.lock.free()
            self.menu.error(BUSY)
            return
        self.leaving.set()
        self.sending.show()

    def on_sending(self, answer: Answer) -> None:
        if answer.kind == "back":
            self.open_main()
        elif answer.id == "cancel":
            self.sending.cancel()
        elif answer.id == "again":
            self.again()

    def send_page(self, title: str, args: Sequence[str]) -> None:
        """A web page: it is read, becomes a PDF and is uploaded."""
        folder = self.cfg.reading_dir

        def work() -> Tuple[str, str]:
            code, data, err = run_ctl([*args, "--dir", folder, "--force", "--json"], sending=self.sending)
            if code != 0 or not data or not data.get("ok"):
                return "failed", err or "Could not send the page"
            self.sending.update(title=str(data.get("title") or title))
            expire_cloud_cache()
            return "done", f"It is in {str(data.get('remote_path') or folder).rpartition('/')[0] or '/'}"

        self.send_here({"title": title, "caption": f"To {folder}", "says": STEPS["read"]}, work)

    def send_files(self, folder: str) -> None:
        """One after the other, each with its own progress."""
        put_dir = folder if folder == folder.rstrip() else f"{folder}/"
        paths = list(self.files)
        if not paths:
            return
        several = len(paths) > 1
        files = [{"name": path.name, "state": "", "note": shell_menu.size(path.stat().st_size) if path.is_file() else ""} for path in paths]

        def work() -> Tuple[str, str]:
            failed = []
            for path, file in zip(paths, files):
                if self.sending.cancelled:
                    break
                markdown = path.suffix.lower() in (".md", ".markdown")
                step = STEPS["typeset"] if markdown else STEPS["connect"]
                note, file["state"] = file["note"], "now"
                self.sending.update(
                    **({"files": files} if several else {}),
                    sent=None,
                    total=None,
                    says=step,
                )
                args = ["send-md", str(path), "--dir", folder] if markdown else ["put", str(path), put_dir]
                code, _data, err = run_ctl([*args, "--force", "--json"], sending=self.sending)
                file.update(state="failed" if code else "done", note=err or "Failed" if code else note)
                if several:
                    self.sending.update(files=files)
                if code:
                    failed.append(f"{path.name}: {err or 'failed'}")
            expire_cloud_cache()
            # Another try is only for these
            self.files = [path for path, file in zip(paths, files) if file["state"] != "done"]
            if failed:
                return "failed", failed[0] if not several else "Some files did not arrive"
            return "done", f"It is in {folder}" if not several else f"They are in {folder}"

        title = paths[0].name if not several else f"{len(paths)} files"
        first_step = STEPS["typeset"] if paths[0].suffix.lower() in (".md", ".markdown") else STEPS["connect"]
        about: Dict[str, Any] = {"title": title, "caption": f"To {folder}", "says": first_step}
        if several:
            about["files"] = files
        self.send_here(about, work)
        self.again = lambda: self.send_files(folder)

    def pull(self, document: str, annotated: bool) -> None:
        name = document.rpartition("/")[2]

        def work() -> Tuple[str, str]:
            args = ["get", document, str(self.cfg.download_dir), "--json", *(["--annotations"] if annotated else [])]
            code, data, err = run_ctl(args, sending=self.sending)
            if code != 0 or not data or not data.get("ok"):
                return "failed", err or f"Could not download {name}"
            return "done", str(data.get("warning") or f"It is in {self.cfg.download_dir_display}")

        self.send_here({"title": name, "caption": "From the reMarkable Cloud", "icon": "download", "pulls": True, "says": STEPS["connect"]}, work)

    def start(self, name: str, says: str, work: Callable[[], None]) -> None:
        """An action that takes some time, and leaves the page where it is."""
        def run() -> None:
            try:
                with action_lock() as free:
                    if not free:
                        raise RuntimeError(BUSY)
                    work()
            except Exception as exc:
                if not self.menu.open:
                    title, tag = self.FAILED[name]
                    notify(title, str(exc), urgency="critical", timeout_ms=8000, sync_tag=tag)
                raise

        self.working[name] = says
        self.show_main()
        self.menu.job(name, run)

    # ---- The main page

    def open_main(self) -> None:
        """It is there before anything was asked."""
        self.wants_tab = False
        self.asking += 2
        self.show_main()
        self.menu.job("tab", get_live_browser_tab)
        self.menu.job("clipboard", read_clipboard_url)

    def show_main(self) -> None:
        stream = get_active_stream()
        paired = has_rmapi_credentials()
        status = [] if paired else ["Not paired"]
        if stream:
            starting = str(stream.get("status") or "running") == "starting"
            status.append("Screen Share: " + ("Connecting…" if starting else f"Active ({_stream_transport_label(stream)})"))
        self.menu.show({
            "id": "main",
            "columns": 2,
            "accent": "secondary",
            "search": "title",
            "placeholder": "Search reMarkable Actions…",
            "icon": {"name": "tablet"},
            "status": " • ".join(status),
            "busy": self.asking > 0,
        }, self.main_rows(stream, paired))

    def main_rows(self, stream: Optional[Dict[str, Any]], paired: bool) -> List[Dict[str, Any]]:
        rows = []

        def add(name: str, title: str, icon: str, subtitle: str = "", state: str = "", keywords: str = "") -> None:
            if name in self.working:
                subtitle, state = self.working[name], "busy"
            rows.append(row(name, title, icon, subtitle=subtitle, keywords=f"{subtitle} {keywords}", state=[state] if state else []))

        if self.sending.runs:
            rows.append(self.sending.row())
        if stream:
            add("stream_stop", "Stop Screen Share", "screen-share-stop", _stream_transport_label(stream), "active")
        if not paired:
            add("auth", "Authenticate Cloud", "key", "Pair Device", "active")
        if self.tab:
            browser = str(self.tab.get("browser_name") or "Browser")
            title = str(self.tab.get("title") or "").strip() or _domain(str(self.tab["url"]))
            add("send_browser", f"Send {browser} Tab", "web", title)
        else:
            add("send_browser", "Send Browser Tab", "web", "No page is open" if self.tab_is_known else "The page that is open")
        if self.clip_url:
            add("send_url", "Send URL", "link", f"Clipboard: {self.clip_url.split('://', 1)[-1]}")
        else:
            add("send_url", "Send URL", "link", "Paste or type")
        add("send_files", "Send Local File", "upload", "PDF, EPUB or Markdown via Yazi")
        add("browse", "Browse Library", "download", "Pull from reMarkable")
        if not stream:
            add("stream_start", "Share Screen", "screen-share")
        add("open_downloads", "Open Downloads Folder", "folder", self.cfg.download_dir_display)
        add("refresh", "Refresh Cloud Cache", "refresh")
        if paired:
            add("auth", "Re-pair Device", "key", "reMarkable Cloud", keywords="authenticate")
        return rows

    def on_main(self, answer: Answer) -> Optional[int]:
        if answer.kind != "pick":
            return None
        if self.wants_tab:
            # Something else was chosen while the browser was asked
            self.wants_tab = False
            self.working.pop("send_browser", None)
        action = answer.id
        if action == "sending":
            self.sending.show()
        elif action in ("send_browser", "send_url", "send_files", "browse", "refresh") and not has_rmapi_credentials():
            self.show_pair()
        elif action == "send_browser":
            if self.tab:
                return self.send_tab(self.tab)
            self.wants_tab = True
            self.working["send_browser"] = "Asking the browser…"
            if self.tab_is_known:
                # Maybe there is one by now
                self.tab_is_known = False
                self.asking += 1
                self.menu.job("tab", get_live_browser_tab)
            self.show_main()
        elif action == "send_url":
            self.open_url()
        elif action == "send_files":
            # Before files are picked for nothing
            with self.lock as free:
                if not free:
                    self.menu.error(BUSY)
                    return None
            return self.pick_files()
        elif action == "browse":
            self.open_library()
        elif action == "refresh":
            self.start("refresh", "Syncing…", self.refresh)
        elif action == "stream_start":
            self.menu.close()
            return cmd_stream_start()
        elif action == "stream_stop":
            self.start("stream_stop", "Stopping…", self.stop_stream)
        elif action == "auth":
            return self.pair()
        elif action == "open_downloads":
            return self.open_downloads()
        return None

    def refresh(self) -> None:
        entries = load_cloud_entries()
        if self.menu.open:
            self.menu.note("reMarkable Cloud Synced")
        else:
            notify("reMarkable Cloud Synced", synced(self.cfg, entries), sync_tag="remarkable-sync")

    def stop_stream(self) -> None:
        rc, _data, err = run_ctl(["stream-stop", "--json"], timeout=12.0)
        if rc != 0:
            raise RuntimeError(err or "Failed to stop reMarkable screen share.")
        if not self.menu.open:
            notify("reMarkable Screen Share Stopped", urgency="low", timeout_ms=3500, sync_tag="remarkable-stream", transient=True)

    def open_downloads(self) -> Optional[int]:
        try:
            self.cfg.download_dir.mkdir(parents=True, exist_ok=True)
        except OSError as exc:
            self.menu.error(f"Could not create {self.cfg.download_dir_display}: {exc.strerror}")
            return None
        self.menu.close()
        open_in_yazi(self.cfg.download_dir)
        return 0

    def show_pair(self) -> None:
        self.menu.show({
            "id": "pair",
            "parent": "main",
            "accent": "secondary",
            "input": "none",
            "placeholder": "reMarkable Cloud",
            "icon": {"name": "tablet"},
            "body": {
                "icon": {"name": "tablet"},
                "text": "reMarkable Cloud Not Paired",
                "detail": "Pair once with a code from my.remarkable.com/device/browser/connect.",
            },
        }, [row("pair", "Pair reMarkable Cloud", "key")])

    def on_pair(self, answer: Answer) -> Optional[int]:
        if answer.kind == "pick":
            return self.pair()
        self.open_main()
        return None

    def pair(self) -> int:
        """The code is typed in a terminal, never here."""
        self.menu.close()
        launch_auth_terminal()
        return 0

    # ---- Web pages

    def send_tab(self, tab: Dict[str, Any]) -> Optional[int]:
        title = str(tab.get("title") or "").strip() or _domain(str(tab["url"]))
        self.send_page(title, ["send-browser", *(["--browser", str(tab["browser"])] if tab.get("browser") else [])])
        return None

    @staticmethod
    def uploaded(code: int) -> int:
        expire_cloud_cache()
        return code

    def open_url(self, no_tab: bool = False) -> None:
        self.no_tab, self.typing = no_tab, False
        self.menu.job("clipboard", read_clipboard_url)
        self.asking += 1
        self.show_url()

    def show_url(self) -> None:
        text = "From the clipboard, or type another one" if self.clip_url else "The article becomes a PDF"
        self.menu.show({
            "id": "url",
            "parent": "main",
            "accent": "secondary",
            "input": "query",
            "placeholder": "https://…",
            "icon": {"name": "link"},
            "text": f"No page is open in the browser • {text}" if self.no_tab else text,
            "other": {"id": "url", "label": "Send this URL", "when": "always", "icon": {"name": "typed"}},
        }, [row("clipboard", self.clip_url, "link")] if self.clip_url and not self.typing else [])

    def on_url(self, answer: Answer) -> Optional[int]:
        if answer.kind == "query":
            # What is typed can be a part of the one in the clipboard, and is meant
            if self.typing != bool(answer.text.strip()):
                self.typing = not self.typing
                self.show_url()
            return None
        if answer.kind != "pick":
            self.open_main()
            return None
        typed = answer.text if answer.text.strip() else self.clip_url
        if not typed:
            return None
        url = shell_menu.web_address(typed)
        if url is None:
            self.menu.error(f"Not a web address: {shell_menu.plain(typed)}")
        elif not has_rmapi_credentials():
            self.show_pair()
        else:
            self.send_page(_domain(url), ["send-url", url])
        return None

    # ---- Files

    def pick_files(self) -> Optional[int]:
        """Yazi needs the keyboard, so the window goes. The next one belongs to another process."""
        if not has_rmapi_credentials():
            self.show_pair()
            return None
        self.leaving.set()
        self.menu.close()
        picked = pick_files_with_yazi()
        if not picked:
            return 0
        supported, unsupported = sort_files(picked)
        if not supported:
            notify_skipped(unsupported)
            return 1
        state = shell_menu.hand_over(runtime_dir(), {"files": [str(path) for path in supported], "skipped": unsupported})
        return shell_menu.resume([get_bins()["menu"], "remarkable"], state)

    def sync(self) -> None:
        """What the cloud has. What it had is there at once, and behind it comes the new list."""
        if self.entries is None:
            self.entries = load_cloud_cache(allow_stale=True)
        if load_cloud_cache() is None:
            self.load()

    def load(self) -> None:
        if not self.syncing:
            self.syncing = True
            stop = self.leaving = threading.Event()
            self.menu.job("library", lambda: load_cloud_entries(stop))

    def open_folders(self) -> None:
        self.sync()
        self.show_folders()

    def show_folders(self) -> None:
        self.menu.show({
            "id": "folders",
            "parent": "main",
            "accent": "secondary",
            **shell_menu.tiles(3),
            "search": "title",
            "placeholder": "Select Folder…",
            "icon": {"name": "folder"},
            "hint": self.files[0].name if len(self.files) == 1 else f"{len(self.files)} files",
            "text": f"Skipped: {', '.join(self.skipped[:4])}" if self.skipped else "",
            "busy": self.syncing,
            "other": {"id": "path", "label": "Use this path", "when": "always", "icon": {"name": "typed"}},
        }, self.folder_rows())

    def folder_rows(self) -> List[Dict[str, Any]]:
        default = default_folder(self.cfg, self.files)
        rows = []
        for path in destination_folders(self.cfg, default, self.entries or []):
            parent, _, name = path.rstrip("/").rpartition("/")
            where = (parent or "/") if name else "Top level"
            rows.append(row(
                f"folder:{path}",
                name or "/",
                "folder",
                subtitle=f"{where} • Default" if path == default else where,
                keywords=path,
                state=["active"] if path == default else [],
            ))
        return [*rows, row("new", "New Folder…", "folder-new", state=["urgent"])]

    def on_folders(self, answer: Answer) -> Optional[int]:
        if answer.kind != "pick":
            self.open_main()
            return None
        if answer.id == "new":
            self.menu.show({
                "id": "folder-new",
                "parent": "folders",
                "accent": "secondary",
                "layout": "prompt",
                "input": "text",
                "placeholder": "/Reading/Articles",
                "icon": {"name": "folder-open"},
                "text": "Missing parent folders are created automatically",
            })
            return None
        if answer.action == "path":
            return self.upload_to_typed(answer.text)
        return self.upload(answer.id.removeprefix("folder:"))

    def on_folder_new(self, answer: Answer) -> Optional[int]:
        if answer.kind == "submit":
            return self.upload_to_typed(answer.text)
        self.show_folders()
        return None

    def upload_to_typed(self, text: str) -> Optional[int]:
        # Every path begins at the top, also if that was not typed
        return self.upload("/" + text.strip().strip("/")) if text.strip() else None

    def upload(self, folder: str) -> Optional[int]:
        self.send_files(folder)
        return None

    # ---- The library

    def open_library(self) -> None:
        if not has_rmapi_credentials():
            self.show_pair()
            return
        self.sync()
        self.show_library()

    def show_library(self) -> None:
        """What was opened or changed last comes first, in sections. In a list, as names of documents are long."""
        now, docs = datetime.datetime.now().astimezone(), []
        for doc in documents(self.entries or []):
            raw = str(doc.get("modified_client") or "")
            if raw.endswith("Z"):
                raw = raw[:-1] + "+00:00"
            try:
                then = datetime.datetime.fromisoformat(raw).astimezone()
            except ValueError:
                then = datetime.datetime.fromtimestamp(0).astimezone()
            docs.append((not doc.get("starred"), -then.timestamp(), then, doc))
        rows = []
        for plain_one, _, then, doc in sorted(docs, key=lambda one: one[:2]):
            path = str(doc.get("path") or doc.get("name") or "")
            folder, _, name = path.rpartition("/")
            section, when = since(then, now)
            page = int(doc.get("current_page") or 0)
            rows.append(row(
                f"doc:{path}", name or path, "document" if plain_one else "pin",
                subtitle=f"{folder or '/'} · Page {page + 1}" if page else folder or "/",
                hint=when if then.timestamp() else "", keywords=path, section=section if plain_one else "Starred",
            ))
        rows.append(row("refresh", "Refresh Document List", "refresh", state=["quiet", "busy"] if self.syncing else ["quiet"], section="Library"))
        self.menu.show({
            "id": "library",
            "parent": "main",
            "accent": "secondary",
            "placeholder": "Search reMarkable Documents…",
            "icon": {"name": "tablet"},
            "text": "No documents found in reMarkable Cloud." if self.entries is not None and not docs and not self.syncing else "",
            "busy": self.syncing,
        }, rows if docs or not self.syncing else [])

    def on_library(self, answer: Answer) -> None:
        if answer.kind != "pick":
            self.open_main()
        elif answer.id == "refresh":
            self.load()
            self.show_library()
        else:
            self.document = answer.id.removeprefix("doc:")
            folder, _, name = self.document.rpartition("/")
            self.menu.show({
                "id": "format",
                "parent": "library",
                "accent": "secondary",
                "placeholder": "Choose Format…",
                "icon": {"name": "download"},
                "body": {"icon": {"name": "document"}, "caption": folder or "/", "text": shell_menu.plain(name)},
            }, [
                row("annotated", "Download PDF with Annotations", "annotated"),
                row("raw", "Download Raw Document", "document", subtitle=".rmdoc"),
            ])

    def on_format(self, answer: Answer) -> Optional[int]:
        if answer.kind != "pick":
            self.show_library()
            return None
        self.pull(self.document, answer.id == "annotated")
        return None


def _domain(url: str) -> str:
    return urllib.parse.urlparse(url).netloc.removeprefix("www.")


def cmd_open_menu(args: Sequence[str]) -> int:
    """In the window of the shell, which starts us again as `rofi-remarkable menu`."""
    menu = get_bins()["menu"]
    # With our environment: it says whether this is the last way to open it
    os.execvp(menu, [menu, "remarkable", *args])


def cmd_send_web_or_open_menu(cfg: RemarkableUIConfig, url: str) -> int:
    """`send-web` without a window, unless there is neither a URL nor an open page."""
    tab = None if url else get_live_browser_tab()
    if not url and not tab:
        return cmd_open_menu(["send-web"])
    # Waits for a click, which must not keep others from their action
    if not ensure_authenticated_interactive():
        return 2

    def send() -> int:
        code = send_browser_tab_with_notifications(tab, cfg.reading_dir) if tab else send_url_with_notifications(url, cfg.reading_dir)
        return RemarkableMenu.uploaded(code)

    return _with_action_lock(send)


def action_lock() -> shell_menu.Lock:
    return shell_menu.Lock(runtime_dir() / "action.lock")


def _with_action_lock(fn: Callable[[], int]) -> int:
    with action_lock() as free:
        if free:
            return fn()
    notify(
        "reMarkable",
        f"{BUSY}.",
        urgency="low",
        timeout_ms=3000,
        sync_tag="remarkable-status",
        transient=True,
    )
    return 0


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(prog="rofi-remarkable")
    sub = parser.add_subparsers(dest="cmd")

    sub.add_parser("menu").add_argument("args", nargs="*")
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
    if cmd == "refresh":
        if uses_shell() and not ensure_authenticated_interactive():
            return 2
        return _with_action_lock(lambda: cmd_refresh(cfg))

    if uses_shell():
        if cmd == "send-web":
            return cmd_send_web_or_open_menu(cfg, (args.url or "").strip())
        # The shell starts it with pipes. In a terminal it is the command that opens it
        if args.cmd == "menu" and not sys.stdin.isatty():
            return RemarkableMenu(Menu.start(), cfg).run(args.args)
        return cmd_open_menu(args.args if args.cmd == "menu" else [cmd] if args.cmd else [])

    if cmd == "send-web":
        return _with_action_lock(lambda: cmd_send_web(cfg, explicit_url=args.url))
    if cmd == "send-files":
        return _with_action_lock(lambda: cmd_send_files(cfg))
    if cmd == "browse":
        return _with_action_lock(lambda: cmd_browse(cfg))
    return _with_action_lock(lambda: cmd_menu(cfg))


if __name__ == "__main__":
    sys.exit(main())
