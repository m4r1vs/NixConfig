import argparse
import dataclasses
import json
import os
import re
import selectors
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path
from typing import Callable, Dict, List, Optional, Sequence, Tuple

import shell_menu
from shell_menu import Answer, Menu, Sending, row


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
        # Opens the menu, as `scripts.menu NAME ARGUMENTS…`
        "menu": _bin("ROFI_AIRDROP_MENU", "menu"),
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
    value: Optional[int] = None,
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
    if value is not None:
        cmd.extend(["-h", f"int:value:{value}"])
    cmd.append(summary)
    if body:
        cmd.append(body)
    try:
        subprocess.run(cmd, check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except OSError:
        pass


class Cancelled(Exception):
    """The window was closed, or its page left."""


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
    proc = Path(f"/proc/{pid}")
    try:
        cmdline = ""
        for _ in range(20):
            cmdline = (proc / "cmdline").read_bytes().replace(b"\x00", b" ").decode("utf-8", errors="replace")
            # Empty for a moment while it starts, and for good once it has ended
            if cmdline or (proc / "stat").read_text(errors="replace").rpartition(")")[2].split()[0] == "Z":
                break
            time.sleep(0.01)
    except OSError:
        pf.unlink(missing_ok=True)
        return None
    if not cmdline or (expected_substr and expected_substr not in cmdline):
        pf.unlink(missing_ok=True)
        return None
    return pid


def _write_pid(name: str, pid: int) -> None:
    # In one step: who reads an empty file takes it for a broken one, and removes it
    tmp = runtime_dir() / f"{name}.pid.{os.getpid()}"
    tmp.write_text(f"{pid}\n", encoding="utf-8")
    tmp.replace(_pid_file(name))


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
            # One that we started is still there until we have asked for its end
            os.waitpid(pid, os.WNOHANG)
        except ChildProcessError:
            pass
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


def ensure_radio_up(
    mode: str = "persistent",
    timeout: float = 15.0,
    *,
    cancelled: Optional[threading.Event] = None,
    quiet: bool = False,
) -> Tuple[bool, str]:
    """Ensure `awdl0` has an IPv6 link-local address. Returns (started_by_us, addr).

    `quiet` without a notification, and `cancelled` ends it with `Cancelled`.
    """
    cancelled = cancelled or threading.Event()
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

    if cancelled.is_set():
        raise Cancelled
    if not quiet:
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
        if cancelled.wait(0.25):
            break

    _terminate_pid(proc.pid, timeout=4.0)
    _pid_file("radio").unlink(missing_ok=True)
    (rdir / "radio.mode").unlink(missing_ok=True)
    if cancelled.is_set():
        raise Cancelled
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
# Browse / Send / Doctor
# ---------------------------------------------------------------------------

BUSY = "Another AirDrop operation is already running"
SCAN_SECONDS = 8
# How long nobody can have seen a page yet, and how fast a held key comes again at least
SEEN_SECONDS = 0.7
REPEAT_SECONDS = 0.25


def action_lock() -> shell_menu.Lock:
    """For what uses the radio: only one at a time can."""
    return shell_menu.Lock(runtime_dir() / "action.lock")


def last_lines(text: str, most: int = 4) -> str:
    """The end of what owly said, without its progress."""
    lines = [line.strip() for line in text.splitlines()]
    return "\n".join([line for line in lines if line and not re.fullmatch(r"\d+ / \d+ bytes", line)][-most:])


class Radio:
    """The radio for one page: the lock, awdl0, and scans for devices.

    Each scan is a thread that tells the page through `report`, with one of
    ("status", text), ("device", device), ("done", None) and ("failed", reason).
    Whatever happens, `release` has to follow: the machine is offline until then,
    if we were the ones who turned the radio on.
    """

    def __init__(self, cfg: AirdropConfig, report: Callable[["Radio", str, object], None], before: Optional["Radio"] = None) -> None:
        self._cfg = cfg
        self._report = report
        # Of the page before, which may still be turned off
        self._before = before
        self._lock = action_lock()
        self._started = False
        self._cancelled = threading.Event()
        self._enough = threading.Event()
        self._browse: Optional[subprocess.Popen] = None
        self._thread: Optional[threading.Thread] = None
        self.released = threading.Event()
        self.up = False
        self.failed = ""

    def scan(self) -> None:
        """Turns the radio on first, if it is not."""
        self._thread = threading.Thread(target=self._scan)
        self._thread.start()

    def only_up(self) -> None:
        self._enough.set()
        self.scan()

    def cancel(self) -> None:
        self._cancelled.set()
        self._enough.set()
        if self._browse is not None and self._browse.poll() is None:
            self._browse.terminate()

    def _scan(self) -> None:
        self.failed = ""
        try:
            if self._before is not None:
                self._before.released.wait()
            if not self._lock.take():
                raise RuntimeError(BUSY)
            if get_awdl_link_local() is None:
                self._report(self, "status", "Starting the radio, Wi-Fi pauses…")
            started, _addr = ensure_radio_up(mode="transient", cancelled=self._cancelled, quiet=True)
            self._started = self._started or started
            self.up = True
            if not self._enough.is_set():
                self._report(self, "status", "Looking for devices…")
                self._look()
            self._report(self, "done", None)
        except Cancelled:
            pass
        except Exception as exc:
            self.failed = str(exc) or type(exc).__name__
            self._report(self, "failed", self.failed)

    def _look(self) -> None:
        """owly says each device as soon as it answers."""
        with tempfile.TemporaryFile(dir=runtime_dir()) as errors:
            browse = self._browse = subprocess.Popen(
                [get_bins()["owly"], "browse", f"--name={self._cfg.device_name}", "--seconds", str(SCAN_SECONDS)],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=errors,
                text=True,
                errors="replace",
            )
            limit = threading.Timer(SCAN_SECONDS + 10, browse.kill)
            limit.start()
            try:
                # `enough` came before there was a program to end
                if self._enough.is_set():
                    browse.terminate()
                assert browse.stdout is not None
                with browse.stdout as lines:
                    for line in lines:
                        for device in parse_browse_output(line):
                            self._report(self, "device", device)
                status = browse.wait()
            finally:
                limit.cancel()
            if status != 0 and not self._enough.is_set():
                errors.seek(0)
                raise RuntimeError(last_lines(errors.read().decode("utf-8", "replace")) or f"owly browse exited with status {status}")

    def enough(self) -> None:
        """No more scans. Returns when the radio is up, or `failed` says why not."""
        self._enough.set()
        if self._browse is not None and self._browse.poll() is None:
            self._browse.terminate()
        if self._thread is not None:
            self._thread.join()

    def release(self, silent: bool = False) -> None:
        """Ends everything. Wi-Fi comes back, unless the radio was on before or somebody receives."""
        self._cancelled.set()
        try:
            self.enough()
            if self._started and not is_receiver_running():
                stop_radio(silent=silent)
        finally:
            self._lock.free()
            self.released.set()


def send_to(cfg: AirdropConfig, target: str, name: str, *, files: Sequence[Path] = (), urls: Sequence[str] = ()) -> int:
    """`target` is what owly finds the device by, `name` what it is called."""
    bins = get_bins()
    what = item_summary(files, urls)
    notify(
        "AirDrop Sending",
        f"Sending {what} to {name}...",
        urgency="low",
        timeout_ms=10000,
        sync_tag="airdrop-send",
        transient=True,
        icon="sending",
    )
    # With `=`, as the name of a device can begin with a dash
    cmd = [bins["owly"], "send", f"--name={cfg.device_name}", f"--to={target}", *(f"--url={url}" for url in urls)]
    if files:
        cmd.extend(["--", *map(str, files)])
    try:
        res = subprocess.run(cmd, stdin=subprocess.DEVNULL, capture_output=True, text=True, errors="replace", check=False)
    except OSError as exc:
        notify_send_error(str(exc))
        return 1
    if res.returncode == 0:
        notify(
            "AirDrop Delivered",
            f"Sent {what} to {name}",
            urgency="normal",
            timeout_ms=5000,
            sync_tag="airdrop-send",
            icon="sending",
        )
        return 0
    if "declined" in res.stdout.lower():
        notify(
            "AirDrop Declined",
            f"{name} declined {what}",
            urgency="normal",
            timeout_ms=5000,
            sync_tag="airdrop-send",
            icon="confused",
        )
        return 1
    # The reason is on the output, and on the other one what happened before
    reason = re.search(r"^failed: (.+)", res.stdout, re.MULTILINE)
    notify(
        "AirDrop Send Failed",
        reason.group(1).strip() if reason else last_lines(res.stderr) or last_lines(res.stdout) or f"exit status {res.returncode}",
        urgency="critical",
        timeout_ms=8000,
        sync_tag="airdrop-send",
    )
    return res.returncode


def send_and_watch(
    cfg: AirdropConfig, target: str, name: str, *, files: Sequence[Path] = (), urls: Sequence[str] = (), sending: Sending,
) -> Tuple[str, str]:
    """Like `send_to`, but it listens to owly meanwhile. How it ends, and a text for that."""
    cmd = [get_bins()["owly"], "send", f"--name={cfg.device_name}", f"--to={target}", *(f"--url={url}" for url in urls)]
    if files:
        cmd.extend(["--", *map(str, files)])
    try:
        owly = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True)
    except OSError as exc:
        return "failed", str(exc)

    def stop() -> None:
        if owly.poll() is None:
            try:
                os.killpg(owly.pid, signal.SIGTERM)
            except OSError:
                pass

    sending.stopper(stop)
    assert owly.stdout is not None and owly.stderr is not None
    said, rest = [], b""
    with owly.stdout, owly.stderr:
        while data := os.read(owly.stderr.fileno(), 65536):
            # The count of bytes is written over the one before
            *lines, rest = re.split(rb"[\r\n]", rest + data)
            # Nothing follows a count until the next one comes
            for line in [*lines, rest]:
                text = line.decode("utf-8", "replace").strip()
                moved = re.fullmatch(r"(\d+) / (\d+) bytes", text)
                if moved:
                    sending.update(sent=int(moved[1]), total=int(moved[2]), says="Finishing…" if moved[1] == moved[2] else "")
                elif text.startswith("looking for"):
                    sending.update(says=f"Looking for {name}…")
                elif text.startswith("sending to"):
                    sending.update(says=f"Waiting for {name} to accept…")
                elif text == "accepted":
                    sending.update(says="Accepted, it begins…")
                elif text and line is not rest:
                    said.append(text)
        tail = rest.decode("utf-8", "replace").strip()
        if tail and not (
            re.fullmatch(r"(\d+) / (\d+) bytes", tail)
            or tail.startswith(("looking for", "sending to"))
            or tail == "accepted"
        ):
            said.append(tail)
        output = owly.stdout.read().decode("utf-8", "replace")
    code = owly.wait()
    if code == 0:
        return "done", f"Delivered to {name}"
    if "declined" in output.lower():
        return "declined", f"{name} declined it"
    reason = re.search(r"^failed: (.+)", output, re.MULTILINE)
    return "failed", reason.group(1).strip() if reason else last_lines("\n".join(said)) or f"owly ended with status {code}"


def tell_sending(state: Dict[str, object], line: str) -> None:
    """Without a window, notifications have what it would show."""
    end, title = str(state["end"]), str(state["title"])
    names = {"done": "AirDrop Delivered", "declined": "AirDrop Declined", "failed": "AirDrop Send Failed", "cancelled": "AirDrop Cancelled"}
    sent, total = state.get("sent"), state.get("total")
    pct = min(100, max(0, int(100 * sent / total))) if isinstance(sent, int) and isinstance(total, int) and total and not end else None
    notify(
        names.get(end, "AirDrop Sending"),
        f"{title}\n{line}" if line else title,
        urgency="critical" if end == "failed" else "normal" if end else "low",
        timeout_ms=5000 if end else 10000,
        sync_tag="airdrop-send",
        transient=not end,
        icon="confused" if end == "declined" else None if end == "failed" else "sending",
        value=pct,
    )


def known_devices() -> List[str]:
    """Names of those that something was sent to, the last one first."""
    names = load_prefs().get("devices")
    return [name for name in names if isinstance(name, str)] if isinstance(names, list) else []


def remember_device(name: str) -> None:
    same = normalize_sender_name(name)
    if not same:
        return
    try:
        save_prefs({**load_prefs(), "devices": [name, *(old for old in known_devices() if normalize_sender_name(old) != same)][:6]})
    except OSError:
        pass


def forget_device(name: str) -> None:
    same = normalize_sender_name(name)
    if not same:
        return
    try:
        save_prefs({**load_prefs(), "devices": [old for old in known_devices() if normalize_sender_name(old) != same]})
    except OSError:
        pass


def file_size(path: Path) -> str:
    try:
        return "" if path.is_dir() else shell_menu.size(path.stat().st_size)
    except OSError:
        return ""


def device_icon(name: str) -> str:
    """What it says of itself, as owly does not know more than the name."""
    low = name.lower()
    kinds = (("iphone", "phone"), ("ipad", "tablet"), ("book", "laptop"), ("laptop", "laptop"), ("mac", "computer"), ("watch", "watch"))
    return next((icon for word, icon in kinds if word in low), "apple")


KNOWN_ACTIONS = [
    {"id": "send", "label": "Send"},
    {"id": "forget", "label": "Forget", "key": "alt+x", "confirm": "Forget this device?", "danger": True},
]


def notify_send_error(reason: str) -> None:
    notify("AirDrop Error", reason, urgency="critical", timeout_ms=8000, sync_tag="airdrop-send")


def item_summary(files: Sequence[Path], urls: Sequence[str]) -> str:
    if files:
        return files[0].name if len(files) == 1 else f"{len(files)} files"
    return urls[0]


def run_doctor() -> Tuple[str, bool]:
    """What owly says about the radio, and whether all is well."""
    try:
        res = subprocess.run(
            [get_bins()["owly"], "doctor"],
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            errors="replace",
            timeout=10.0,
            check=False,
        )
    except subprocess.TimeoutExpired:
        return "owly doctor did not answer", False
    except OSError as exc:
        return f"Failed to run owly doctor: {exc}", False
    return (res.stdout or res.stderr or "No output from owly doctor").strip(), res.returncode == 0


def cmd_doctor() -> int:
    output, well = run_doctor()
    notify(
        "AirDrop Radio Doctor",
        output,
        urgency="normal" if well else "critical",
        timeout_ms=10000,
        sync_tag="airdrop-doctor",
    )
    return 0


# ---------------------------------------------------------------------------
# The menu, in the window of wayland-shell
# ---------------------------------------------------------------------------

class AirdropMenu:
    """Its pages. What takes time runs in threads and comes back as `news`."""

    typed_name = {"id": "name", "label": "Send to this name", "when": "always", "icon": {"name": "typed"}}

    def __init__(self, menu: Menu) -> None:
        self.menu = menu
        self.cfg = load_config()
        self.primary = self.cfg.auto_accept_from[0] if self.cfg.auto_accept_from else DEFAULT_AUTO_ACCEPT[0]
        # The main page. `working` has what is said in a row while its action runs
        self.known = False
        self.receiving = False
        self.radio_up = False
        self.clip_url: Optional[str] = None
        self.working: Dict[str, str] = {}
        # The page with the devices, and the radio of the one before
        self.pages = 0
        self.radio: Optional[Radio] = None
        self.last_radio: Optional[Radio] = None
        self.scanning = False
        self.status = ""
        self.devices: List[DiscoveredDevice] = []
        self.browsing = False
        self.files: List[Path] = []
        self.urls: List[str] = []
        # When it was shown, and when a key was last ignored on it
        self.shown_at = 0.0
        self.ignored_at = 0.0
        self.sending = Sending(menu, runtime_dir(), {"placeholder": "AirDrop", "icon": {"name": "share"}}, tell_sending)
        self.again: Tuple[str, str] = ("", "")

    def run(self, args: Sequence[str]) -> int:
        what = args[0] if args else ""
        files = []
        if what == "send-files":
            return self.pick_files()
        if what == "resume" and len(args) > 1:
            files = [Path(name) for name in shell_menu.texts(shell_menu.take_over(runtime_dir(), args[1]), "files")]
        if files or what == "browse":
            self.open_devices(files=files, browsing=not files)
        elif self.sending.join():
            self.sending.show()
        else:
            self.open_main()
        pages = {"sending": self.on_sending, "main": self.on_main, "doctor": self.on_doctor, "url": self.on_url, "devices": self.on_devices, "name": self.on_name}
        while True:
            answer = self.menu.wait(self.sending.wakes)
            if answer is None:
                self.sending.tick()
                if self.menu.open and self.page == "main":
                    self.show_main()
                continue
            if answer.kind == "closed":
                if self.sending.ours and not self.sending.finished:
                    self.sending.changed()
                    if self.sending.runs:
                        continue
                else:
                    self.sending.leave()
                if self.radio is not None:
                    self.radio.release()
                self.wait_for_radio()
                return 0
            if answer.kind == "news" and answer.id == "sending":
                self.sending.changed()
                if self.menu.open:
                    self.refresh_main()
                # Nobody waits for it any more
                if not self.menu.open and not self.sending.runs:
                    self.wait_for_radio()
                    return 0
                continue
            code = self.on_news(answer) if answer.kind == "news" else pages[self.page](answer)
            if code is not None:
                self.wait_for_radio()
                return code

    @property
    def page(self) -> str:
        return self.menu.page_id.split(":")[0]

    def on_news(self, answer: Answer) -> None:
        value = answer.value
        if answer.id == "radio":
            self.on_radio(*value)
        elif answer.id == "doctor":
            if self.page == "doctor":
                self.show_doctor(*(value if isinstance(value, tuple) else (str(value), False)))
        elif answer.id == "state":
            self.known = True
            if not isinstance(value, Exception):
                self.radio_up, self.clip_url = value
            self.refresh_main()
        else:
            self.working.pop(answer.id, None)
            problem = str(value) if isinstance(value, Exception) else value[0]
            if not isinstance(value, Exception):
                self.radio_up = value[1]
            self.refresh_main()
            if problem:
                # On another page it has to say what it is about
                self.menu.error(problem if self.page == "main" else f"{'Radio' if answer.id == 'stop_radio' else 'Receiving'}: {problem}")

    # ---- The main page

    def open_main(self) -> None:
        """What is known without asking is there at once."""
        self.known = False
        self.show_main()

        def ask() -> Tuple[bool, Optional[str]]:
            self.wait_for_radio()
            return is_radio_running(), read_clipboard_url()

        self.menu.job("state", ask)

    def refresh_main(self) -> None:
        if self.page == "main":
            self.show_main()

    def show_main(self) -> None:
        # While it starts or stops, the row stays what it was
        if "receive" not in self.working:
            self.receiving = is_receiver_running()
        if self.receiving:
            status = "Receiving · Wi-Fi paused"
        elif self.radio_up:
            status = "Radio active"
        else:
            status = "Idle" if self.known else ""
        self.menu.show({
            "id": "main",
            "columns": 2,
            "search": "title",
            "placeholder": "AirDrop…",
            "icon": {"name": "share"},
            "status": status,
            "busy": not self.known,
        }, self.main_rows())

    def main_rows(self) -> List[Dict[str, object]]:
        rows = []

        def add(name: str, title: str, icon: str, subtitle: str, state: str = "", action: str = "open") -> None:
            if name in self.working:
                subtitle, state = self.working[name], "busy"
            # The row can change while a key is pressed, so its action says what it was
            rows.append(row(name, title, icon, subtitle=subtitle, state=[state] if state else [], actions=[{"id": action, "label": title}]))

        if self.sending.runs:
            rows.append(self.sending.row())
        if self.receiving:
            add("receive", "Stop receiving", "receive-stop", self.cfg.download_dir_display, "active", "stop")
        else:
            add("receive", "Start receiving", "download", f"Visible as {self.cfg.device_name}", action="start")
        add("send_files", "Send files", "upload", "Pick with Yazi")
        if self.clip_url:
            add("send_url", "Send clipboard URL", "link", self.clip_url.split("://", 1)[-1], action="clipboard")
        else:
            add("send_url", "Send URL", "link", "Type a link", action="type")
        if is_auto_accept_enabled():
            add("auto", "Auto-accept", "checked", f"On · {self.primary}", "active")
        else:
            add("auto", "Auto-accept", "unchecked", f"Off · {self.primary}")
        add("browse", "Browse nearby", "find", "Find devices")
        add("folder", "Open folder", "folder", "In Yazi")
        add("doctor", "Radio doctor", "diagnose", "Check the radio")
        if self.receiving or self.radio_up:
            if "stop_radio" in self.working or _read_live_pid("radio", "owly") is not None:
                add("stop_radio", "Stop radio", "wifi-4", "Restore Wi-Fi")
            else:
                add("stop_radio", "Stop radio", "wifi-4", "Started by something else", "disabled")
        return rows

    def on_main(self, answer: Answer) -> Optional[int]:
        if answer.kind != "pick":
            return None
        if answer.id == "sending":
            self.sending.show()
        elif answer.id == "receive":
            self.start("receive", *(
                ("Starting the radio, Wi-Fi pauses…", self.start_receiving) if answer.action == "start" else ("Stopping…", self.stop_everything)
            ))
        elif answer.id == "stop_radio":
            self.start("stop_radio", "Stopping…", self.stop_everything)
        elif answer.id == "auto":
            try:
                set_auto_accept_enabled(not is_auto_accept_enabled())
            except OSError as exc:
                self.menu.error(f"Could not save it: {exc.strerror}")
            self.show_main()
        elif answer.id == "doctor":
            self.show_doctor()
            self.menu.job("doctor", run_doctor)
        elif answer.id == "folder":
            return self.open_folder()
        elif answer.id == "send_url" and answer.action == "type":
            self.menu.show({
                "id": "url",
                "parent": "main",
                "placeholder": "https://…",
                "icon": {"name": "link"},
                # Without rows and text there would be an empty strip
                "text": "Type a link",
                "other": {"id": "url", "label": "Send this URL", "when": "always", "icon": {"name": "typed"}},
            }, [])
        elif self.radio_is_taken():
            # Before files are picked for nothing
            self.menu.error(BUSY)
        elif answer.id == "send_files":
            return self.pick_files()
        elif answer.id == "browse":
            self.open_devices(browsing=True)
        elif answer.id == "send_url" and self.clip_url:
            self.open_devices(urls=[self.clip_url])
        return None

    def start(self, name: str, says: str, work: Callable[[], Tuple[str, bool]]) -> None:
        """An action that takes some time, and leaves the page where it is."""
        self.working[name] = says
        self.show_main()
        self.menu.job(name, work)

    def wait_for_radio(self) -> None:
        if self.last_radio is not None:
            self.last_radio.released.wait()

    def radio_is_taken(self) -> bool:
        """By another process. One of ours that is still being turned off is only waited for."""
        if self.last_radio is not None and not self.last_radio.released.is_set():
            return False
        with action_lock() as free:
            return not free

    def start_receiving(self) -> Tuple[str, bool]:
        """Until we are visible. Why not, and whether the radio is up."""
        self.wait_for_radio()
        with action_lock() as free:
            if not free:
                return BUSY, is_radio_running()
            if is_receiver_running():
                return "", True
            visible = runtime_dir() / "receive.state.json"
            visible.unlink(missing_ok=True)
            _start_receive_daemon()
            until = time.monotonic() + 20.0
            while self.menu.open and time.monotonic() < until and not visible.exists():
                if not is_receiver_running():
                    said = re.findall(r"^\[[\d:]+\] error: (.+)", _tail_file(runtime_dir() / "receive.log", 20), re.MULTILINE | re.DOTALL)
                    return said[-1] if said else "Could not start receiving", is_radio_running()
                time.sleep(0.1)
        return "", is_radio_running()

    def stop_everything(self) -> Tuple[str, bool]:
        """Programs get some seconds to end."""
        self.wait_for_radio()
        with action_lock() as free:
            if not free:
                return BUSY, is_radio_running()
            # The receiver says itself that it has stopped
            received = stop_receiver(stop_radio_too=False)
            if stop_radio(silent=received or self.menu.open) and not received:
                self.menu.note("Stopped AWDL radio — Wi-Fi reconnecting…")
        return "", is_radio_running()

    def open_folder(self) -> Optional[int]:
        try:
            self.cfg.download_dir.mkdir(parents=True, exist_ok=True)
        except OSError as exc:
            self.menu.error(f"Could not create {self.cfg.download_dir_display}: {exc.strerror}")
            return None
        self.menu.close()
        open_in_yazi(self.cfg.download_dir)
        return 0

    def show_doctor(self, output: str = "", well: bool = True) -> None:
        body: Dict[str, object] = {"caption": "Radio doctor", "icon": {"name": "diagnose"}, "text": "Checking the radio…", "size": "small"}
        if output:
            body.update(text=output, mono=True, state="active" if well else "urgent")
        self.menu.show({
            "id": "doctor",
            "parent": "main",
            "layout": "text",
            "input": "none",
            "placeholder": "AirDrop",
            "icon": {"name": "share"},
            "busy": not output,
            "body": body,
        })

    def on_doctor(self, answer: Answer) -> None:
        if answer.kind == "back":
            self.open_main()

    def on_url(self, answer: Answer) -> None:
        if answer.kind == "back":
            self.open_main()
        elif answer.text.strip():
            url = shell_menu.web_address(answer.text)
            if url is None:
                self.menu.error(f"Not a web address: {shell_menu.plain(answer.text)}")
            elif self.radio_is_taken():
                self.menu.error(BUSY)
            else:
                self.open_devices(urls=[url])

    def pick_files(self) -> int:
        """Yazi needs the keyboard, so the window goes. The next one belongs to another process."""
        self.menu.close()
        files = pick_files_with_yazi()
        if not files:
            return 0
        state = shell_menu.hand_over(runtime_dir(), {"files": [str(path) for path in files]})
        return shell_menu.resume([get_bins()["menu"], "airdrop"], state)

    # ---- The page with the devices

    def open_devices(self, *, files: Sequence[Path] = (), urls: Sequence[str] = (), browsing: bool = False) -> None:
        self.files, self.urls, self.browsing = list(files), list(urls), browsing
        # A page of its own each time, or it gets the text that was typed on the last one
        self.pages += 1
        self.radio = Radio(self.cfg, lambda *news: self.menu.news("radio", news), self.last_radio)
        self.scan()

    def scan(self, **view: object) -> None:
        assert self.radio is not None
        self.devices, self.status, self.scanning = [], "", True
        self.radio.scan()
        self.show_devices(**view)
        self.shown_at = time.monotonic()

    def on_radio(self, radio: Radio, kind: str, value: object) -> None:
        if radio is not self.radio:
            return
        if kind == "status":
            self.status = str(value)
        elif kind == "device":
            assert isinstance(value, DiscoveredDevice)
            self.devices.append(value)
        else:
            self.scanning, self.status = False, ""
        if self.page == "devices":
            self.show_devices()
        if kind == "failed" and self.page in ("devices", "name"):
            self.menu.error(str(value))

    def show_devices(self, **more: object) -> None:
        assert self.radio is not None
        rows = self.device_rows()
        nobody = not self.scanning and not self.radio.failed and not self.devices
        view: Dict[str, object] = {
            "id": f"devices:{self.pages}",
            "parent": "main",
            **shell_menu.tiles(3 if len(rows) <= 6 else 4),
            "search": "title",
            "placeholder": "Send to…",
            "icon": {"name": "upload"},
            "status": self.status,
            "busy": self.scanning,
            **more,
        }
        if self.browsing:
            view["placeholder"] = "Browse nearby…"
            view["icon"] = {"name": "find"}
            if nobody:
                view["text"] = "No nearby AirDrop receivers found."
            elif self.devices and not self.scanning:
                view["status"] = "Pick files next"
        else:
            view["hint"] = shell_menu.plain(item_summary(self.files, self.urls))
            if nobody:
                view["status"] = "Nobody answered"
            if self.scanning or self.radio.up:
                view["other"] = self.typed_name
        self.menu.show(view, rows)

    def device_rows(self) -> List[Dict[str, object]]:
        """Those that something was sent to before are there at once, and light up when they answer.

        They keep their place, and whoever is new comes behind them.
        """
        assert self.radio is not None
        rows = []
        saved = [] if self.browsing else known_devices()
        ours = normalize_sender_name(self.primary)
        forgettable = {normalize_sender_name(name) for name in saved if normalize_sender_name(name) != ours}
        known = list(saved)
        if not self.browsing and ours not in map(normalize_sender_name, known):
            known.append(self.primary)
        found = {normalize_sender_name(device.name): device for device in reversed(self.devices)}
        matched = set()
        if self.scanning or self.radio.up:
            for name in known:
                device = found.pop(normalize_sender_name(name), None)
                actions = KNOWN_ACTIONS if normalize_sender_name(name) in forgettable else []
                if device is not None:
                    matched.add(device.instance)
                    rows.append(row(f"known:{name}", device.name, device_icon(name), subtitle="Nearby", state=["active"], actions=actions))
                else:
                    rows.append(row(f"known:{name}", name, device_icon(name), subtitle="" if self.scanning else "No answer", state=["quiet"], actions=actions))
        names = [normalize_sender_name(device.name) for device in self.devices]
        for device in self.devices:
            if device.instance in matched:
                continue
            several = names.count(normalize_sender_name(device.name)) > 1
            rows.append(row(f"device:{device.instance}", device.name, device_icon(device.name), subtitle=device.instance if several else "Nearby", state=["active"]))
        if self.browsing and self.scanning and not rows:
            # The first row is selected and stays it, which should be a device
            return []
        rows.append(row("scan", "Scan again", "refresh", state=["quiet", "busy"] if self.scanning else ["quiet"]))
        if not self.browsing and (self.scanning or self.radio.up):
            rows.append(row("type", "Type a name", "typed", state=["quiet"]))
        return rows

    def too_soon(self) -> bool:
        """Whether Enter was still meant for the page before.

        A device is selected from the start, and what was sent to it cannot be taken back.
        """
        now = time.monotonic()
        if now - self.shown_at >= SEEN_SECONDS and now - self.ignored_at >= REPEAT_SECONDS:
            return False
        self.ignored_at = now
        return True

    def on_devices(self, answer: Answer) -> Optional[int]:
        assert self.radio is not None
        # With some text it was searched for
        if answer.kind == "pick" and answer.action != "forget" and answer.id.split(":")[0] in ("primary", "known", "device") and not answer.text and self.too_soon():
            return None
        if answer.kind == "back":
            self.last_radio, self.radio = self.radio, None
            threading.Thread(target=self.last_radio.release, kwargs={"silent": True}).start()
            self.open_main()
        elif answer.id == "scan":
            # The first row again, and not this one
            known = known_devices()
            first = f"known:{known[0] if known else self.primary}" if not self.browsing else ""
            self.scan(**({"select": first} if first else {}))
        elif answer.id == "type":
            self.menu.show({
                "id": "name",
                "parent": self.menu.page_id,
                "placeholder": "Device Name…",
                "icon": {"name": "typed"},
                "text": "Type a name",
                "other": self.typed_name,
            }, [])
        elif answer.action == "name":
            return self.send(answer.text.strip())
        elif answer.id.startswith("known:"):
            name = answer.id.removeprefix("known:")
            if answer.action == "forget":
                forget_device(name)
                self.show_devices()
                self.menu.note(f"Forgot {shell_menu.plain(name)}")
                return None
            return self.send(name)
        elif answer.id == "primary":
            return self.send(self.primary)
        else:
            for device in self.devices:
                if answer.id == f"device:{device.instance}":
                    several = [normalize_sender_name(d.name) for d in self.devices].count(normalize_sender_name(device.name)) > 1
                    return self.send(device.name, device.instance if several else "")
        return None

    def on_name(self, answer: Answer) -> Optional[int]:
        if answer.kind == "back":
            assert self.radio is not None
            self.show_devices()
            if self.radio.failed:
                self.menu.error(self.radio.failed)
        elif answer.text.strip():
            return self.send(answer.text.strip())
        return None

    def send_here(self, name: str, instance: str = "") -> None:
        """The window stays and shows how far it is. If it is closed, that goes on in notifications."""
        radio = self.radio
        assert radio is not None

        def work() -> Tuple[str, str]:
            try:
                self.sending.stopper(radio.cancel)
                radio.enough()
                if self.sending.cancelled:
                    return "cancelled", "Cancelled"
                if radio.failed and not radio.up:
                    return "failed", radio.failed
                remember_device(name)
                return send_and_watch(self.cfg, instance or name, name, files=self.files, urls=self.urls, sending=self.sending)
            finally:
                # It ends for the user before Wi-Fi is back
                threading.Thread(target=radio.release, kwargs={"silent": True}).start()

        self.again = (name, instance)
        about: Dict[str, object] = {"title": item_summary(self.files, self.urls), "caption": f"To {name}", "says": "" if radio.up else "Starting the radio, Wi-Fi pauses…"}
        if len(self.files) > 1:
            # One archive for owly, so there is no progress for each of them
            about["files"] = [{"name": file.name, "note": file_size(file)} for file in self.files[:6]]
        if not self.sending.start(about, work):
            self.menu.error(BUSY)
            return None
        # `release` is up to the one that sends
        self.last_radio, self.radio = radio, None
        self.sending.show()
        return None

    def on_sending(self, answer: Answer) -> None:
        if answer.kind == "back":
            self.open_main()
        elif answer.id == "cancel":
            self.sending.cancel()
        elif answer.id == "again":
            self.radio = Radio(self.cfg, lambda *news: self.menu.news("radio", news), self.last_radio)
            # Only the radio, as it is known where this goes
            self.radio.only_up()
            self.send_here(*self.again)

    def send(self, name: str, instance: str = "") -> Optional[int]:
        """The window stays for progress, except when browsing picks files in Yazi first."""
        assert self.radio is not None
        if not self.browsing:
            return self.send_here(name, instance)
        self.menu.close()
        try:
            self.radio.enough()
            if self.radio.failed and not self.radio.up:
                notify_send_error(self.radio.failed)
                return 1
            files = pick_files_with_yazi()
            if not files:
                return 0
            remember_device(name)
            return send_to(self.cfg, instance or name, name, files=files)
        finally:
            self.radio.release()


def cmd_open_menu(args: Sequence[str]) -> int:
    """In the window of the shell, which starts us again as `rofi-airdrop menu`."""
    menu = get_bins()["menu"]
    # With our environment: it says whether this is the last way to open it
    os.execvp(menu, [menu, "airdrop", *args])


def _with_action_lock(fn: Callable[[], int]) -> int:
    with action_lock() as free:
        if free:
            return fn()
    notify(
        "AirDrop",
        f"{BUSY}.",
        urgency="low",
        timeout_ms=3000,
        sync_tag="airdrop-status",
        transient=True,
        icon="confused",
    )
    return 0


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(prog="rofi-airdrop")
    sub = parser.add_subparsers(dest="cmd")

    sub.add_parser("menu").add_argument("args", nargs="*")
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
    cmd = args.cmd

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
    if cmd in ("browse", "send-files"):
        return cmd_open_menu([cmd])
    # The shell starts it with pipes. In a terminal it is the command that opens it
    if cmd == "menu" and not sys.stdin.isatty():
        return AirdropMenu(Menu.start()).run(args.args)
    return cmd_open_menu(args.args if cmd else [])


if __name__ == "__main__":
    sys.exit(main())
