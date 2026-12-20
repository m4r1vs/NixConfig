import argparse
import dataclasses
import fcntl
import json
import os
import re
import selectors
import signal
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Dict, List, Optional, Tuple


PROMPT_MARKER = "accept? [y/N] "
DEFAULT_AUTO_ACCEPT = ["Marius' NixBook", "nixbook"]
DEFAULT_DOWNLOAD_DIR = "~/Downloads/AirDrop"
DEFAULT_IFACE = "awdl0"


def _bin(env_key: str, fallback: str) -> str:
    return os.environ.get(env_key) or fallback


def get_bins() -> Dict[str, str]:
    return {
        "owly": _bin("ROFI_AIRDROP_OWLY", "owly"),
        "notify": _bin("ROFI_AIRDROP_NOTIFY", "nixos-notify"),
        "icon_antenna": os.environ.get("ROFI_AIRDROP_ICON_ANTENNA", ""),
        "icon_sending": os.environ.get("ROFI_AIRDROP_ICON_SENDING", ""),
        "icon_confused": os.environ.get("ROFI_AIRDROP_ICON_CONFUSED", ""),
        "icon_panicked": os.environ.get("ROFI_AIRDROP_ICON_PANICKED", ""),
        "rofi": _bin("ROFI_AIRDROP_ROFI", "rofi"),
        "ghostty": _bin("ROFI_AIRDROP_GHOSTTY", "ghostty"),
        "yazi": _bin("ROFI_AIRDROP_YAZI", "yazi"),
        "wl_copy": _bin("ROFI_AIRDROP_WL_COPY", "wl-copy"),
        "wl_paste": _bin("ROFI_AIRDROP_WL_PASTE", "wl-paste"),
        "xdg_open": _bin("ROFI_AIRDROP_XDG_OPEN", "xdg-open"),
        "ip": _bin("ROFI_AIRDROP_IP", "ip"),
    }


def runtime_dir() -> Path:
    base = Path(os.environ.get("XDG_RUNTIME_DIR") or "/tmp") / "rofi-airdrop"
    base.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(base, 0o700)
    except OSError:
        pass
    return base


def state_dir() -> Path:
    base = Path(
        os.environ.get("XDG_STATE_HOME") or (Path.home() / ".local" / "state")
    ) / "rofi-airdrop"
    base.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(base, 0o700)
    except OSError:
        pass
    return base


def config_path() -> Path:
    base = Path(os.environ.get("XDG_CONFIG_HOME") or (Path.home() / ".config"))
    return base / "rofi-airdrop" / "config.json"


@dataclasses.dataclass
class AirdropConfig:
    download_dir: Path
    download_dir_display: str
    auto_accept_from: List[str]
    device_name: str


def load_config() -> AirdropConfig:
    raw: Dict[str, object] = {}
    cfg_file = config_path()
    if cfg_file.is_file():
        try:
            raw = json.loads(cfg_file.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            raw = {}

    dl_raw = str(raw.get("downloadDir") or DEFAULT_DOWNLOAD_DIR)
    dl_path = Path(os.path.expanduser(dl_raw))

    auto_raw = raw.get("autoAcceptFrom")
    if isinstance(auto_raw, list) and all(isinstance(x, str) for x in auto_raw):
        auto_list = list(auto_raw)
    else:
        auto_list = list(DEFAULT_AUTO_ACCEPT)

    default_dev = os.environ.get("ROFI_AIRDROP_DEFAULT_DEVICE_NAME") or socket.gethostname()
    device_name = str(raw.get("deviceName") or default_dev)

    return AirdropConfig(
        download_dir=dl_path,
        download_dir_display=dl_raw,
        auto_accept_from=auto_list,
        device_name=device_name,
    )


def prefs_path() -> Path:
    return state_dir() / "prefs.json"


def load_prefs() -> Dict[str, object]:
    p = prefs_path()
    if p.is_file():
        try:
            data = json.loads(p.read_text(encoding="utf-8"))
            if isinstance(data, dict):
                return data
        except (OSError, json.JSONDecodeError):
            pass
    return {"auto_accept": True}


def save_prefs(prefs: Dict[str, object]) -> None:
    p = prefs_path()
    tmp = p.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(prefs, indent=2) + "\n", encoding="utf-8")
    try:
        os.chmod(tmp, 0o600)
    except OSError:
        pass
    tmp.replace(p)


def is_auto_accept_enabled() -> bool:
    return bool(load_prefs().get("auto_accept", True))


def set_auto_accept_enabled(enabled: bool) -> None:
    prefs = load_prefs()
    prefs["auto_accept"] = bool(enabled)
    save_prefs(prefs)


def normalize_sender_name(name: str) -> str:
    # Normalize curly/typographic apostrophes to ASCII straight apostrophe and casefold.
    translated = name.translate(str.maketrans({
        "\u2018": "'",
        "\u2019": "'",
        "\u02bc": "'",
    }))
    return translated.strip().casefold()


def matches_auto_accept(sender: str, allowlist: List[str]) -> bool:
    norm_sender = normalize_sender_name(sender)
    if not norm_sender:
        return False
    return any(norm_sender == normalize_sender_name(entry) for entry in allowlist)


def parse_rust_debug_string(text: str, start: int = 0) -> Tuple[str, int]:
    """Parse a Rust Debug-formatted string literal ("...") starting at `start`."""
    if start >= len(text) or text[start] != '"':
        raise ValueError(f"Expected opening quote at index {start}")
    out: List[str] = []
    i = start + 1
    n = len(text)
    while i < n:
        ch = text[i]
        if ch == '"':
            return "".join(out), i + 1
        if ch != "\\":
            out.append(ch)
            i += 1
            continue
        i += 1
        if i >= n:
            raise ValueError("Unterminated escape sequence")
        esc = text[i]
        if esc == '"':
            out.append('"')
            i += 1
        elif esc == "'":
            out.append("'")
            i += 1
        elif esc == "\\":
            out.append("\\")
            i += 1
        elif esc == "n":
            out.append("\n")
            i += 1
        elif esc == "r":
            out.append("\r")
            i += 1
        elif esc == "t":
            out.append("\t")
            i += 1
        elif esc == "0":
            out.append("\0")
            i += 1
        elif esc == "x" and i + 2 < n:
            hex_val = text[i + 1:i + 3]
            out.append(chr(int(hex_val, 16)))
            i += 3
        elif esc == "u" and i + 1 < n and text[i + 1] == "{":
            end_brace = text.find("}", i + 2)
            if end_brace == -1:
                raise ValueError("Unterminated unicode escape")
            hex_val = text[i + 2:end_brace]
            out.append(chr(int(hex_val, 16)))
            i = end_brace + 1
        else:
            out.append(esc)
            i += 1
    raise ValueError("Unterminated Rust debug string")


def human_size(num_bytes: int) -> str:
    units = ["B", "KB", "MB", "GB", "TB"]
    val = float(num_bytes)
    for unit in units:
        if val < 1024.0 or unit == units[-1]:
            if unit == "B":
                return f"{int(val)} B"
            return f"{val:.1f} {unit}"
        val /= 1024.0
    return f"{num_bytes} B"


@dataclasses.dataclass
class OfferedItem:
    kind: str  # "file" or "url"
    name: str
    file_type: str = ""
    size_bytes: Optional[int] = None

    def format_short(self) -> str:
        if self.kind == "url":
            return self.name
        if self.size_bytes is not None:
            return f"{self.name} ({human_size(self.size_bytes)})"
        return self.name


@dataclasses.dataclass
class AskEvent:
    sender: str
    model: str
    items: List[OfferedItem]


@dataclasses.dataclass
class WithdrawnEvent:
    pass


@dataclasses.dataclass
class TimedOutEvent:
    pass


@dataclasses.dataclass
class FailedEvent:
    reason: str


@dataclasses.dataclass
class ReadyEvent:
    line: str


@dataclasses.dataclass
class ReceivedFileEvent:
    path: str


@dataclasses.dataclass
class ReceivedUrlEvent:
    url: str


@dataclasses.dataclass
class DiscoveredDevice:
    instance: str
    name: str
    addr: str


def _parse_wants_to_send_line(line: str) -> Optional[Tuple[str, str]]:
    if not line.startswith('"') or not line.endswith(") wants to send:"):
        return None
    try:
        sender, idx = parse_rust_debug_string(line, 0)
        if not line[idx:].startswith(" ("):
            return None
        model, idx2 = parse_rust_debug_string(line, idx + 2)
        if line[idx2:] != ") wants to send:":
            return None
        return sender, model
    except ValueError:
        return None


def _parse_offer_item_line(line: str) -> Optional[OfferedItem]:
    if not line.startswith("  "):
        return None
    body = line[2:]
    if not body.startswith('"'):
        return None
    try:
        label, idx = parse_rust_debug_string(body, 0)
    except ValueError:
        return None
    rest = body[idx:].strip()
    if not rest:
        return OfferedItem(kind="url", name=label)

    size_bytes: Optional[int] = None
    m = re.search(r"\b(\d+)\s+bytes$", rest)
    if m:
        size_bytes = int(m.group(1))
        file_type = rest[:m.start()].strip()
    else:
        file_type = rest
    return OfferedItem(
        kind="file",
        name=label,
        file_type=file_type,
        size_bytes=size_bytes,
    )


class ReceiveStreamParser:
    """Incremental chunk-based parser for `owly receive` stderr & stdout."""

    def __init__(self) -> None:
        self._stderr_buf = ""
        self._stdout_buf = ""
        self._pending_sender: Optional[str] = None
        self._pending_model: Optional[str] = None
        self._pending_items: List[OfferedItem] = []

    def _clear_pending(self) -> None:
        self._pending_sender = None
        self._pending_model = None
        self._pending_items = []

    def feed_stderr(self, chunk: str) -> List[object]:
        events: List[object] = []
        if not chunk:
            return events
        self._stderr_buf += chunk

        while "\n" in self._stderr_buf:
            line, self._stderr_buf = self._stderr_buf.split("\n", 1)
            line = line.rstrip("\r")
            if not line:
                continue

            header = _parse_wants_to_send_line(line)
            if header is not None:
                self._pending_sender, self._pending_model = header
                self._pending_items = []
                continue

            if self._pending_sender is not None and line.startswith("  "):
                item = _parse_offer_item_line(line)
                if item is not None:
                    self._pending_items.append(item)
                    continue

            if line == "the request was withdrawn":
                self._clear_pending()
                events.append(WithdrawnEvent())
            elif line == "timed out":
                self._clear_pending()
                events.append(TimedOutEvent())
            elif line.startswith("transfer failed: "):
                self._clear_pending()
                events.append(FailedEvent(reason=line[len("transfer failed: "):].strip()))
            elif line.startswith("receiving as "):
                events.append(ReadyEvent(line=line))

        # Check for unbuffered prompt without trailing newline: `accept? [y/N] `
        if self._stderr_buf.endswith(PROMPT_MARKER):
            self._stderr_buf = self._stderr_buf[:-len(PROMPT_MARKER)]
            sender = self._pending_sender or "Unknown device"
            model = self._pending_model or ""
            items = list(self._pending_items)
            self._clear_pending()
            events.append(AskEvent(sender=sender, model=model, items=items))

        return events

    def feed_stdout(self, chunk: str) -> List[object]:
        events: List[object] = []
        if not chunk:
            return events
        self._stdout_buf += chunk

        while "\n" in self._stdout_buf:
            line, self._stdout_buf = self._stdout_buf.split("\n", 1)
            line = line.rstrip("\r")
            if not line:
                continue
            if line.startswith('"') and line.endswith('"') and not os.path.exists(line):
                try:
                    decoded, end_idx = parse_rust_debug_string(line, 0)
                    if end_idx == len(line) and re.match(r"^[a-zA-Z][a-zA-Z0-9+.-]*://", decoded):
                        events.append(ReceivedUrlEvent(url=decoded))
                        continue
                except ValueError:
                    pass
            events.append(ReceivedFileEvent(path=line))

        return events


def parse_browse_output(text: str) -> List[DiscoveredDevice]:
    devices: List[DiscoveredDevice] = []
    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        quote_idx = line.find('"')
        if quote_idx <= 0:
            continue
        instance = line[:quote_idx].strip()
        if not instance:
            continue
        try:
            name, end_idx = parse_rust_debug_string(line, quote_idx)
        except ValueError:
            continue
        rest = line[end_idx:].strip()
        addr = rest[1:-1] if rest.startswith("(") and rest.endswith(")") else rest
        devices.append(DiscoveredDevice(instance=instance, name=name, addr=addr))
    return devices


def format_items_summary(items: List[OfferedItem], max_lines: int = 4) -> str:
    if not items:
        return "Incoming AirDrop transfer"
    lines = [item.format_short() for item in items[:max_lines]]
    if len(items) > max_lines:
        lines.append(f"... and {len(items) - max_lines} more")
    return "\n".join(lines)


def decide_incoming_request(
    event: AskEvent,
    auto_accept_enabled: bool,
    allowlist: List[str],
    prompt_fn,
) -> Tuple[bool, str]:
    """Return (accepted, reason) where reason is 'auto', 'user_accept', or 'user_decline'."""
    if auto_accept_enabled and matches_auto_accept(event.sender, allowlist):
        return True, "auto"
    if prompt_fn(event):
        return True, "user_accept"
    return False, "user_decline"


# ---------------------------------------------------------------------------
# System / process helpers
# ---------------------------------------------------------------------------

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
    if icon in ("panicked", "sending", "confused", "antenna"):
        icon_name = bins[f"icon_{icon}"] or bins["icon_antenna"]
    elif urgency == "critical":
        icon_name = bins["icon_panicked"]
    else:
        icon_name = bins["icon_antenna"]
    if icon_name:
        cmd.extend(["-n", icon_name])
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


def _pid_file(name: str) -> Path:
    return runtime_dir() / f"{name}.pid"


def _read_live_pid(name: str, expected_substr: str) -> Optional[int]:
    pf = _pid_file(name)
    if not pf.is_file():
        return None
    try:
        pid = int(pf.read_text(encoding="utf-8").strip())
    except (OSError, ValueError):
        pf.unlink(missing_ok=True)
        return None
    if pid <= 1:
        pf.unlink(missing_ok=True)
        return None
    cmdline_path = Path(f"/proc/{pid}/cmdline")
    try:
        cmdline = cmdline_path.read_bytes().replace(b"\x00", b" ").decode("utf-8", errors="replace")
    except OSError:
        pf.unlink(missing_ok=True)
        return None
    if not cmdline or (expected_substr and expected_substr not in cmdline):
        pf.unlink(missing_ok=True)
        return None
    return pid


def _write_pid(name: str, pid: int) -> None:
    pf = _pid_file(name)
    pf.write_text(f"{pid}\n", encoding="utf-8")


def _terminate_pid(pid: int, timeout: float = 6.0) -> None:
    try:
        os.kill(pid, signal.SIGTERM)
    except ProcessLookupError:
        return
    except OSError:
        return
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return
        except OSError:
            return
        time.sleep(0.15)
    try:
        os.kill(pid, signal.SIGKILL)
    except OSError:
        pass


def get_awdl_link_local(iface: str = DEFAULT_IFACE) -> Optional[str]:
    bins = get_bins()
    try:
        res = subprocess.run(
            [bins["ip"], "-6", "-o", "addr", "show", "dev", iface, "scope", "link"],
            capture_output=True,
            text=True,
            timeout=2.0,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if res.returncode != 0:
        return None
    for line in res.stdout.splitlines():
        if "tentative" in line:
            continue
        m = re.search(r"\binet6\s+(fe80:[0-9a-fA-F:]+)(?:/\d+)?", line)
        if m:
            return m.group(1)
    # Fallback: accept tentative link-local if non-tentative isn't cleared yet
    for line in res.stdout.splitlines():
        m = re.search(r"\binet6\s+(fe80:[0-9a-fA-F:]+)(?:/\d+)?", line)
        if m:
            return m.group(1)
    return None


def is_radio_running() -> bool:
    return _read_live_pid("radio", "owly") is not None or get_awdl_link_local() is not None


def is_receiver_running() -> bool:
    return _read_live_pid("receive", "receive-daemon") is not None


def _tail_file(path: Path, max_lines: int = 6) -> str:
    if not path.is_file():
        return ""
    try:
        lines = [ln.strip() for ln in path.read_text(encoding="utf-8", errors="replace").splitlines() if ln.strip()]
        return "\n".join(lines[-max_lines:])
    except OSError:
        return ""


def ensure_radio_up(mode: str = "persistent", timeout: float = 15.0) -> Tuple[bool, str]:
    """Ensure `awdl0` has an IPv6 link-local address. Returns (started_by_us, addr)."""
    existing_addr = get_awdl_link_local()
    if existing_addr:
        if mode == "persistent" and _read_live_pid("radio", "owly") is not None:
            (runtime_dir() / "radio.mode").write_text("persistent\n", encoding="utf-8")
        return False, existing_addr

    # Clean up any leftover radio pid that didn't bring awdl0 up
    stale_pid = _read_live_pid("radio", "owly")
    if stale_pid is not None:
        _terminate_pid(stale_pid, timeout=4.0)
        _pid_file("radio").unlink(missing_ok=True)

    notify(
        "AirDrop Radio",
        "Starting AWDL radio (Wi-Fi / VPN temporarily pauses in exclusive mode)...",
        urgency="low",
        timeout_ms=4500,
        sync_tag="airdrop-radio",
        transient=True,
    )

    bins = get_bins()
    rdir = runtime_dir()
    log_path = rdir / "radio.log"
    log_file = open(log_path, "wb")
    try:
        proc = subprocess.Popen(
            [bins["owly"], "radio", "up"],
            stdin=subprocess.DEVNULL,
            stdout=log_file,
            stderr=subprocess.STDOUT,
            start_new_session=True,
        )
    finally:
        log_file.close()

    _write_pid("radio", proc.pid)
    (rdir / "radio.mode").write_text(f"{mode}\n", encoding="utf-8")

    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        rc = proc.poll()
        if rc is not None:
            _pid_file("radio").unlink(missing_ok=True)
            (rdir / "radio.mode").unlink(missing_ok=True)
            detail = _tail_file(log_path) or f"owly radio up exited with status {rc}"
            raise RuntimeError(detail)
        addr = get_awdl_link_local()
        if addr:
            # Brief settle for link-local socket bind
            time.sleep(0.25)
            return True, addr
        time.sleep(0.25)

    _terminate_pid(proc.pid, timeout=4.0)
    _pid_file("radio").unlink(missing_ok=True)
    (rdir / "radio.mode").unlink(missing_ok=True)
    detail = _tail_file(log_path) or "Timed out waiting for awdl0 IPv6 link-local address"
    raise RuntimeError(detail)


def stop_radio(silent: bool = False) -> bool:
    """Stop our managed `owly radio up` cleanly so Wi-Fi reconnects."""
    rdir = runtime_dir()
    pid = _read_live_pid("radio", "owly")
    stopped = False
    if pid is not None:
        _terminate_pid(pid, timeout=8.0)
        stopped = True
    _pid_file("radio").unlink(missing_ok=True)
    (rdir / "radio.mode").unlink(missing_ok=True)
    if stopped and not silent:
        notify(
            "AirDrop Radio",
            "Stopped AWDL radio — Wi-Fi reconnecting...",
            urgency="low",
            timeout_ms=4000,
            sync_tag="airdrop-radio",
            transient=True,
        )
    return stopped


def stop_receiver(stop_radio_too: bool = True) -> bool:
    pid = _read_live_pid("receive", "receive-daemon")
    stopped = False
    if pid is not None:
        _terminate_pid(pid, timeout=6.0)
        stopped = True
    _pid_file("receive").unlink(missing_ok=True)
    (runtime_dir() / "receive.state.json").unlink(missing_ok=True)
    if stop_radio_too:
        radio_stopped = stop_radio(silent=stopped)
        stopped = stopped or radio_stopped
    return stopped


def copy_to_clipboard(text: str) -> None:
    bins = get_bins()
    try:
        subprocess.run(
            [bins["wl_copy"]],
            input=text.encode("utf-8"),
            check=False,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=2.0,
        )
    except (OSError, subprocess.SubprocessError):
        pass


def read_clipboard_url() -> Optional[str]:
    bins = get_bins()
    try:
        res = subprocess.run(
            [bins["wl_paste"], "-n"],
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
    if not val or "\n" in val or "\r" in val:
        return None
    if re.match(r"^https?://\S+$", val):
        return val
    return None


def open_in_yazi(path: Path) -> None:
    bins = get_bins()
    subprocess.Popen(
        [bins["ghostty"], "--class=ghostty.yazi", "-e", bins["yazi"], "--", str(path)],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )


def open_url(url: str) -> None:
    bins = get_bins()
    subprocess.Popen(
        [bins["xdg_open"], url],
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
            [
                bins["ghostty"],
                "--class=ghostty.yazi",
                "-e",
                bins["yazi"],
                f"--chooser-file={chooser_path}",
                "--",
                str(start),
            ],
            check=False,
        )
        if not chooser_path.is_file():
            return []
        raw_lines = chooser_path.read_text(encoding="utf-8", errors="replace").splitlines()
        picked: List[Path] = []
        for line in raw_lines:
            candidate = line.strip()
            if not candidate:
                continue
            p = Path(candidate)
            if p.exists():
                picked.append(p)
        return picked
    finally:
        chooser_path.unlink(missing_ok=True)


def run_rofi(
    options: List[str],
    prompt: str,
    *,
    mesg: str = "",
    placeholder: str = "Select an action...",
    width: str = "34em",
    allow_empty_list: bool = False,
) -> Optional[str]:
    bins = get_bins()
    lines = max(1, min(len(options), 10))
    theme_parts = [
        f'entry {{ placeholder: "{placeholder}"; }}',
        f"window {{ width: {width}; }}",
    ]
    if allow_empty_list and not options:
        theme_parts.append("listview { enabled: false; }")
    else:
        theme_parts.append(f"listview {{ lines: {lines}; }}")
    cmd = [
        bins["rofi"],
        "-dmenu",
        "-i",
        "-p",
        prompt,
        "-theme-str",
        "\n".join(theme_parts),
    ]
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


def _spawn_detached_self(args: List[str]) -> subprocess.Popen:
    return subprocess.Popen(
        [sys.executable, os.path.abspath(__file__), *args],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )


def _start_receive_daemon() -> None:
    proc = _spawn_detached_self(["receive-daemon"])
    pid = getattr(proc, "pid", None)
    if isinstance(pid, int) and pid > 1:
        _write_pid("receive", pid)


def cmd_toggle_receive() -> int:
    if is_receiver_running():
        stop_receiver(stop_radio_too=True)
        return 0
    _start_receive_daemon()
    return 0


# ---------------------------------------------------------------------------
# Receiver supervisor daemon
# ---------------------------------------------------------------------------

def cmd_notify_received(kind: str, values: List[str]) -> int:
    if not values:
        return 0
    bins = get_bins()
    recv_icon = bins["icon_sending"] or bins["icon_antenna"]
    icon_args = ["-n", recv_icon] if recv_icon else []
    if kind == "url":
        url = values[0]
        body = url if len(values) == 1 else "\n".join(values)
        res = subprocess.run(
            [
                bins["notify"],
                "-u",
                "normal",
                "-t",
                "15000",
                *icon_args,
                "--action=open=Open URL",
                "--action=copy=Copy URL",
                "--wait",
                "AirDrop Link Received",
                body,
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        action = res.stdout.strip()
        if action == "open":
            open_url(url)
        elif action == "copy":
            copy_to_clipboard("\n".join(values))
        return 0

    paths = [Path(v) for v in values]
    if len(paths) == 1:
        summary = "AirDrop Received"
        body = f"{paths[0].name}\n{paths[0].parent}"
        copy_label = "Copy Path"
        yazi_target = paths[0]
    else:
        summary = f"AirDrop Received ({len(paths)} files)"
        names = [p.name for p in paths[:4]]
        if len(paths) > 4:
            names.append(f"... and {len(paths) - 4} more")
        body = "\n".join(names)
        copy_label = "Copy Paths"
        yazi_target = paths[0]

    res = subprocess.run(
        [
            bins["notify"],
            "-u",
            "normal",
            "-t",
            "15000",
            *icon_args,
            "--action=yazi=Open in Yazi",
            f"--action=copy={copy_label}",
            "--wait",
            summary,
            body,
        ],
        capture_output=True,
        text=True,
        check=False,
    )
    action = res.stdout.strip()
    if action == "yazi":
        open_in_yazi(yazi_target)
    elif action == "copy":
        copy_to_clipboard("\n".join(str(p) for p in paths))
    return 0


def cmd_receive_daemon() -> int:
    cfg = load_config()
    rdir = runtime_dir()
    _write_pid("receive", os.getpid())

    stop_requested = False

    def _on_signal(_signum: int, _frame: object) -> None:
        nonlocal stop_requested
        stop_requested = True

    signal.signal(signal.SIGTERM, _on_signal)
    signal.signal(signal.SIGINT, _on_signal)

    cfg.download_dir.mkdir(parents=True, exist_ok=True)
    log_path = rdir / "receive.log"
    bins = get_bins()
    started_radio = False
    receiver_started = False
    had_error = False
    recv_proc: Optional[subprocess.Popen] = None

    def _log(msg: str) -> None:
        try:
            with open(log_path, "a", encoding="utf-8") as fh:
                fh.write(f"[{time.strftime('%H:%M:%S')}] {msg}\n")
        except OSError:
            pass

    def _prompt_user(event: AskEvent) -> bool:
        body = format_items_summary(event.items)
        title = f"AirDrop from {event.sender}"
        if event.model:
            body = f"{event.model}\n{body}"
        prompt_icon = bins["icon_sending"] or bins["icon_antenna"]
        icon_args = ["-n", prompt_icon] if prompt_icon else []
        prompt_proc = subprocess.Popen(
            [
                bins["notify"],
                "-u",
                "normal",
                "-t",
                "14000",
                *icon_args,
                "-h",
                "string:synchronous:airdrop-request",
                "--action=accept=Accept",
                "--action=decline=Decline",
                "--wait",
                title,
                body,
            ],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
        )
        deadline = time.monotonic() + 14.0
        while time.monotonic() < deadline:
            if stop_requested:
                prompt_proc.terminate()
                try:
                    prompt_proc.wait(timeout=1.0)
                except subprocess.TimeoutExpired:
                    prompt_proc.kill()
                return False
            if prompt_proc.poll() is not None:
                out = prompt_proc.stdout.read().strip() if prompt_proc.stdout else ""
                return out == "accept"
            time.sleep(0.1)
        prompt_proc.terminate()
        try:
            prompt_proc.wait(timeout=1.0)
        except subprocess.TimeoutExpired:
            prompt_proc.kill()
        return False

    try:
        log_path.write_text("", encoding="utf-8")
        started_radio, awdl_addr = ensure_radio_up(mode="persistent")
        _log(f"awdl0 ready at {awdl_addr} (started_radio={started_radio})")

        state_file = rdir / "receive.state.json"
        state_file.write_text(
            json.dumps(
                {
                    "pid": os.getpid(),
                    "started_at": time.time(),
                    "download_dir": str(cfg.download_dir),
                    "device_name": cfg.device_name,
                    "awdl_addr": awdl_addr,
                },
                indent=2,
            ) + "\n",
            encoding="utf-8",
        )

        recv_proc = subprocess.Popen(
            [
                bins["owly"],
                "receive",
                "--name",
                cfg.device_name,
                "--dir",
                str(cfg.download_dir),
            ],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        receiver_started = True
        assert recv_proc.stdout is not None
        assert recv_proc.stderr is not None
        assert recv_proc.stdin is not None

        os.set_blocking(recv_proc.stdout.fileno(), False)
        os.set_blocking(recv_proc.stderr.fileno(), False)

        sel = selectors.DefaultSelector()
        sel.register(recv_proc.stdout, selectors.EVENT_READ, data="stdout")
        sel.register(recv_proc.stderr, selectors.EVENT_READ, data="stderr")

        auto_state = "ON" if is_auto_accept_enabled() else "OFF"
        notify(
            "AirDrop Receiving",
            f"Visible as {cfg.device_name}\nSaving to {cfg.download_dir_display}\nAuto-accept: {auto_state}",
            urgency="low",
            timeout_ms=5000,
            sync_tag="airdrop-status",
            icon="sending",
        )

        parser = ReceiveStreamParser()
        pending_files: List[str] = []
        pending_urls: List[str] = []
        last_output_ts = 0.0

        def _flush_received() -> None:
            nonlocal pending_files, pending_urls
            if pending_files:
                _spawn_detached_self(["notify-received", "--kind", "file", *pending_files])
                pending_files = []
            if pending_urls:
                _spawn_detached_self(["notify-received", "--kind", "url", *pending_urls])
                pending_urls = []

        while not stop_requested:
            ready = sel.select(timeout=0.2)
            now = time.monotonic()

            for key, _mask in ready:
                stream = key.fileobj
                tag = key.data
                try:
                    raw_bytes = os.read(stream.fileno(), 4096)
                except BlockingIOError:
                    continue
                except OSError:
                    raw_bytes = b""

                if not raw_bytes:
                    sel.unregister(stream)
                    continue

                text = raw_bytes.decode("utf-8", errors="replace")
                _log(f"{tag}: {text.rstrip()}")

                events = (
                    parser.feed_stderr(text) if tag == "stderr" else parser.feed_stdout(text)
                )
                for ev in events:
                    if isinstance(ev, AskEvent):
                        accepted, reason = decide_incoming_request(
                            ev,
                            is_auto_accept_enabled(),
                            cfg.auto_accept_from,
                            _prompt_user,
                        )
                        try:
                            recv_proc.stdin.write(b"y\n" if accepted else b"n\n")
                            recv_proc.stdin.flush()
                        except BrokenPipeError:
                            pass
                        if reason == "auto":
                            notify(
                                f"AirDrop: Auto-accepting from {ev.sender}",
                                format_items_summary(ev.items),
                                urgency="normal",
                                timeout_ms=5000,
                                sync_tag="airdrop-request",
                                icon="sending",
                            )
                        _log(f"ask from {ev.sender!r}: accepted={accepted} ({reason})")
                    elif isinstance(ev, ReceivedFileEvent):
                        pending_files.append(ev.path)
                        last_output_ts = now
                    elif isinstance(ev, ReceivedUrlEvent):
                        pending_urls.append(ev.url)
                        last_output_ts = now
                    elif isinstance(ev, WithdrawnEvent):
                        notify(
                            "AirDrop",
                            "Transfer request was withdrawn by sender.",
                            urgency="low",
                            timeout_ms=3500,
                            sync_tag="airdrop-request",
                            transient=True,
                            icon="confused",
                        )
                    elif isinstance(ev, TimedOutEvent):
                        notify(
                            "AirDrop",
                            "Transfer request timed out.",
                            urgency="low",
                            timeout_ms=3500,
                            sync_tag="airdrop-request",
                            transient=True,
                            icon="confused",
                        )
                    elif isinstance(ev, FailedEvent):
                        notify(
                            "AirDrop Transfer Failed",
                            ev.reason,
                            urgency="normal",
                            timeout_ms=6000,
                            sync_tag="airdrop-request",
                            icon="panicked",
                        )

            if (pending_files or pending_urls) and (now - last_output_ts >= 0.2):
                _flush_received()

            if recv_proc.poll() is not None:
                _flush_received()
                if not stop_requested:
                    err_detail = _tail_file(log_path) or f"owly receive exited ({recv_proc.returncode})"
                    notify(
                        "AirDrop Receiver Stopped",
                        err_detail,
                        urgency="normal",
                        timeout_ms=6000,
                        sync_tag="airdrop-status",
                        icon="panicked",
                    )
                break

        _flush_received()
        sel.close()
        return 0
    except Exception as exc:
        had_error = True
        _log(f"error: {exc}")
        notify(
            "AirDrop Error",
            str(exc),
            urgency="critical",
            timeout_ms=8000,
            sync_tag="airdrop-status",
        )
        return 1
    finally:
        if recv_proc is not None and recv_proc.poll() is None:
            recv_proc.terminate()
            try:
                recv_proc.wait(timeout=3.0)
            except subprocess.TimeoutExpired:
                recv_proc.kill()
        _pid_file("receive").unlink(missing_ok=True)
        (rdir / "receive.state.json").unlink(missing_ok=True)
        if started_radio or _read_live_pid("radio", "owly") is not None:
            stop_radio(silent=True)
        if not had_error and (receiver_started or started_radio):
            notify(
                "AirDrop",
                "Stopped receiving — Wi-Fi reconnecting...",
                urgency="low",
                timeout_ms=4000,
                sync_tag="airdrop-status",
                transient=True,
            )


# ---------------------------------------------------------------------------
# Interactive operations (Browse / Send / Doctor / Menu)
# ---------------------------------------------------------------------------

def browse_devices(cfg: AirdropConfig, seconds: int = 8) -> List[DiscoveredDevice]:
    bins = get_bins()
    notify(
        "AirDrop",
        f"Scanning for nearby AirDrop devices ({seconds}s)...",
        urgency="low",
        timeout_ms=seconds * 1000,
        sync_tag="airdrop-scan",
        transient=True,
    )
    res = subprocess.run(
        [
            bins["owly"],
            "browse",
            "--name",
            cfg.device_name,
            "--seconds",
            str(seconds),
        ],
        capture_output=True,
        text=True,
        timeout=seconds + 10,
        check=False,
    )
    return parse_browse_output(res.stdout)


def choose_target_and_send(
    cfg: AirdropConfig,
    *,
    files: Optional[List[Path]] = None,
    urls: Optional[List[str]] = None,
    preselected_target: Optional[str] = None,
) -> int:
    bins = get_bins()
    files = files or []
    urls = urls or []
    if not files and not urls:
        return 0

    started_radio = False
    try:
        started_radio, _addr = ensure_radio_up(mode="transient")

        target = preselected_target
        while target is None:
            devices = browse_devices(cfg, seconds=8)
            entry_map: Dict[str, str] = {}
            options: List[str] = []

            found_norms = {normalize_sender_name(d.name) for d in devices}
            for dev in devices:
                label = f"󰀵  {dev.name}  ({dev.instance})"
                options.append(label)
                entry_map[label] = dev.name

            # Offer direct fallback for configured primary MacBook even if asleep during browse
            primary_name = cfg.auto_accept_from[0] if cfg.auto_accept_from else "Marius' NixBook"
            if normalize_sender_name(primary_name) not in found_norms:
                direct_label = f"󰌢  {primary_name} (direct)"
                options.append(direct_label)
                entry_map[direct_label] = primary_name

            rescan_label = "󰑐  Rescan (8s)"
            manual_label = "󰌌  Enter Device Name..."
            options.extend([rescan_label, manual_label])

            if files:
                item_desc = files[0].name if len(files) == 1 else f"{len(files)} files"
            else:
                item_desc = urls[0]
            mesg = (
                f"Found {len(devices)} device(s) • Sending {item_desc}"
                if devices
                else f"No devices answered scan • Sending {item_desc}"
            )
            chosen = run_rofi(
                options,
                "AirDrop Target",
                mesg=mesg,
                placeholder="Choose AirDrop receiver...",
            )
            if not chosen:
                return 0
            if chosen == rescan_label:
                continue
            if chosen == manual_label:
                manual = run_rofi(
                    [],
                    "Device Name",
                    placeholder="e.g. Marius' NixBook",
                    width="26em",
                    allow_empty_list=True,
                )
                if not manual:
                    return 0
                target = manual
            else:
                target = entry_map.get(chosen, chosen)

        summary_item = (
            files[0].name
            if len(files) == 1
            else (f"{len(files)} files" if files else urls[0])
        )
        notify(
            "AirDrop Sending",
            f"Sending {summary_item} to {target}...",
            urgency="low",
            timeout_ms=10000,
            sync_tag="airdrop-send",
            transient=True,
            icon="sending",
        )

        cmd = [bins["owly"], "send", "--name", cfg.device_name, "--to", target]
        if urls:
            for u in urls:
                cmd.extend(["--url", u])
        else:
            cmd.extend(str(p) for p in files)

        res = subprocess.run(cmd, capture_output=True, text=True, check=False)
        if res.returncode == 0:
            notify(
                "AirDrop Delivered",
                f"Sent {summary_item} to {target}",
                urgency="normal",
                timeout_ms=5000,
                sync_tag="airdrop-send",
                icon="sending",
            )
            return 0
        if res.returncode == 1 or "declined" in res.stdout.lower():
            notify(
                "AirDrop Declined",
                f"{target} declined {summary_item}",
                urgency="normal",
                timeout_ms=5000,
                sync_tag="airdrop-send",
                icon="confused",
            )
            return 1

        detail = (res.stderr or res.stdout or f"exit status {res.returncode}").strip()
        detail_lines = [ln for ln in detail.splitlines() if ln.strip()]
        short_err = "\n".join(detail_lines[-4:])
        notify(
            "AirDrop Send Failed",
            short_err,
            urgency="critical",
            timeout_ms=8000,
            sync_tag="airdrop-send",
        )
        return res.returncode or 2
    except Exception as exc:
        notify(
            "AirDrop Error",
            str(exc),
            urgency="critical",
            timeout_ms=8000,
            sync_tag="airdrop-send",
        )
        return 1
    finally:
        if started_radio and not is_receiver_running():
            stop_radio()


def cmd_browse(cfg: AirdropConfig) -> int:
    started_radio = False
    chosen_device: Optional[str] = None
    try:
        started_radio, _addr = ensure_radio_up(mode="transient")
        devices = browse_devices(cfg, seconds=8)
        if not devices:
            notify(
                "AirDrop Browse",
                "No nearby AirDrop receivers found.",
                urgency="low",
                timeout_ms=4500,
                sync_tag="airdrop-scan",
                icon="confused",
            )
            return 0

        entry_map: Dict[str, str] = {}
        options: List[str] = []
        for dev in devices:
            label = f"󰀵  {dev.name}  ({dev.instance})"
            options.append(label)
            entry_map[label] = dev.name

        chosen = run_rofi(
            options,
            "Nearby AirDrop",
            mesg="Select a device to pick files with Yazi and send",
            placeholder="Found devices...",
        )
        if chosen and chosen in entry_map:
            chosen_device = entry_map[chosen]
    except Exception as exc:
        notify(
            "AirDrop Browse Failed",
            str(exc),
            urgency="critical",
            timeout_ms=7000,
            sync_tag="airdrop-scan",
        )
        return 1
    finally:
        if started_radio and chosen_device is None and not is_receiver_running():
            stop_radio()

    if chosen_device is not None:
        try:
            picked = pick_files_with_yazi()
            if picked:
                return choose_target_and_send(cfg, files=picked, preselected_target=chosen_device)
        finally:
            if started_radio and not is_receiver_running():
                stop_radio()
    return 0


def cmd_doctor() -> int:
    bins = get_bins()
    try:
        res = subprocess.run(
            [bins["owly"], "doctor"],
            capture_output=True,
            text=True,
            timeout=10.0,
            check=False,
        )
        output = (res.stdout or res.stderr or "No output from owly doctor").strip()
    except (OSError, subprocess.SubprocessError) as exc:
        output = f"Failed to run owly doctor: {exc}"
        res = None
    urgency = "normal" if (res is not None and res.returncode == 0) else "critical"
    notify(
        "AirDrop Radio Doctor",
        output,
        urgency=urgency,
        timeout_ms=10000,
        sync_tag="airdrop-doctor",
    )
    return 0


def cmd_menu() -> int:
    cfg = load_config()
    receiving = is_receiver_running()
    radio_up = is_radio_running()
    auto_accept = is_auto_accept_enabled()
    clip_url = read_clipboard_url()

    primary_mac = cfg.auto_accept_from[0] if cfg.auto_accept_from else "Marius' NixBook"
    auto_label_state = "ON" if auto_accept else "OFF"
    auto_icon = "󰄬" if auto_accept else "󰄱"

    options: List[str] = []
    actions: Dict[str, str] = {}

    if receiving:
        lbl = f"󰓛  Stop Receiving (Active — {cfg.download_dir_display})"
        options.append(lbl)
        actions[lbl] = "stop_receive"
    else:
        lbl = f"󰇚  Start Receiving (Visible as {cfg.device_name})"
        options.append(lbl)
        actions[lbl] = "start_receive"

    send_files_lbl = "󰕒  Send Files (Yazi)"
    options.append(send_files_lbl)
    actions[send_files_lbl] = "send_files"

    if clip_url:
        short_url = clip_url if len(clip_url) <= 38 else clip_url[:35] + "..."
        send_url_lbl = f"󰌷  Send Clipboard URL ({short_url})"
        options.append(send_url_lbl)
        actions[send_url_lbl] = "send_clip_url"
    else:
        send_url_lbl = "󰌷  Send URL..."
        options.append(send_url_lbl)
        actions[send_url_lbl] = "send_manual_url"

    toggle_auto_lbl = f"{auto_icon}  Auto-Accept {primary_mac}: {auto_label_state}"
    options.append(toggle_auto_lbl)
    actions[toggle_auto_lbl] = "toggle_auto"

    browse_lbl = "󰍉  Browse Nearby Devices"
    options.append(browse_lbl)
    actions[browse_lbl] = "browse"

    open_dir_lbl = "󰉋  Open AirDrop Folder (Yazi)"
    options.append(open_dir_lbl)
    actions[open_dir_lbl] = "open_dir"

    doctor_lbl = "󰓅  Radio Doctor"
    options.append(doctor_lbl)
    actions[doctor_lbl] = "doctor"

    if radio_up:
        stop_radio_lbl = "󰖪  Stop Radio & Restore Wi-Fi"
        options.append(stop_radio_lbl)
        actions[stop_radio_lbl] = "stop_radio"

    if receiving:
        status_mesg = f"Receiving as {cfg.device_name} • Auto-accept: {auto_label_state} • Wi-Fi paused"
    elif radio_up:
        status_mesg = f"Radio active (awdl0) • Auto-accept: {auto_label_state}"
    else:
        status_mesg = f"Idle • Auto-accept {primary_mac}: {auto_label_state}"

    chosen = run_rofi(
        options,
        "AirDrop",
        mesg=status_mesg,
        placeholder="AirDrop actions...",
    )
    if not chosen:
        return 0

    action = actions.get(chosen)
    if action == "start_receive":
        _start_receive_daemon()
        return 0
    if action == "stop_receive":
        stop_receiver(stop_radio_too=True)
        return 0
    if action == "send_files":
        picked = pick_files_with_yazi()
        if not picked:
            return 0
        return choose_target_and_send(cfg, files=picked)
    if action == "send_clip_url" and clip_url:
        return choose_target_and_send(cfg, urls=[clip_url])
    if action == "send_manual_url":
        url = run_rofi(
            [],
            "Send URL",
            placeholder="https://...",
            width="30em",
            allow_empty_list=True,
        )
        if not url:
            return 0
        return choose_target_and_send(cfg, urls=[url])
    if action == "toggle_auto":
        new_val = not auto_accept
        set_auto_accept_enabled(new_val)
        notify(
            "AirDrop Auto-Accept",
            f"Auto-accept for {primary_mac}: {'ON' if new_val else 'OFF'}",
            urgency="low",
            timeout_ms=3000,
            sync_tag="airdrop-prefs",
            transient=True,
        )
        return 0
    if action == "browse":
        return cmd_browse(cfg)
    if action == "open_dir":
        cfg.download_dir.mkdir(parents=True, exist_ok=True)
        open_in_yazi(cfg.download_dir)
        return 0
    if action == "doctor":
        return cmd_doctor()
    if action == "stop_radio":
        stop_receiver(stop_radio_too=True)
        return 0
    return 0


def _with_action_lock(fn) -> int:
    lock_path = runtime_dir() / "action.lock"
    with open(lock_path, "w", encoding="utf-8") as lock_file:
        try:
            fcntl.flock(lock_file.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            notify(
                "AirDrop",
                "Another AirDrop operation is already running.",
                urgency="low",
                timeout_ms=3000,
                sync_tag="airdrop-status",
                transient=True,
                icon="confused",
            )
            return 0
        return fn()


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(prog="rofi-airdrop")
    sub = parser.add_subparsers(dest="cmd")

    sub.add_parser("menu")
    sub.add_parser("receive-daemon")
    sub.add_parser("start-receive")
    sub.add_parser("toggle-receive")
    sub.add_parser("stop")
    sub.add_parser("doctor")
    sub.add_parser("browse")
    sub.add_parser("send-files")

    nr = sub.add_parser("notify-received")
    nr.add_argument("--kind", choices=["file", "url"], required=True)
    nr.add_argument("values", nargs="+")

    args = parser.parse_args(argv)
    cmd = args.cmd or "menu"

    if cmd == "notify-received":
        return cmd_notify_received(args.kind, args.values)
    if cmd == "receive-daemon":
        return cmd_receive_daemon()
    if cmd == "start-receive":
        if not is_receiver_running():
            _start_receive_daemon()
        return 0
    if cmd == "toggle-receive":
        return _with_action_lock(cmd_toggle_receive)
    if cmd == "stop":
        stop_receiver(stop_radio_too=True)
        return 0
    if cmd == "doctor":
        return cmd_doctor()
    if cmd == "browse":
        return _with_action_lock(lambda: cmd_browse(load_config()))
    if cmd == "send-files":
        def _send() -> int:
            cfg = load_config()
            picked = pick_files_with_yazi()
            if not picked:
                return 0
            return choose_target_and_send(cfg, files=picked)
        return _with_action_lock(_send)
    return _with_action_lock(cmd_menu)


if __name__ == "__main__":
    sys.exit(main())
