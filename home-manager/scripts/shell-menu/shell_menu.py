"""Menus of wayland-shell in Python: pages out, answers in.

The shell starts a menu as a program, reads its pages from the output and
writes what the user did to its input, see docs/PROTOCOL.md of the shell.
Shared by rofi-airdrop and rofi-remarkable, which bring it with them.
"""

import fcntl
import json
import os
import queue
import re
import signal
import subprocess
import tempfile
import threading
import time
import urllib.parse
from pathlib import Path
from typing import IO, Any, Callable, Dict, List, NamedTuple, Optional, Sequence, Tuple


class Answer(NamedTuple):
    """What happened next.

    `pick` has the row, its action and the typed text, which is all there is if
    it was no row. `submit` has the text of a field, `query` what was typed so far
    if the `input` of the page is `query`, `back` nothing, and after
    `closed` there is no window any more. `news` is from a thread of our own:
    the `id` it was given and its value, see `Menu.job`.
    """

    kind: str
    id: str = ""
    action: str = ""
    text: str = ""
    value: Any = None


class Menu:
    """The window. All but `wait` can be called from any thread."""

    def __init__(self, from_shell: int, to_shell: int) -> None:
        """Two file descriptors, which nothing else may use."""
        self._to = to_shell
        self._writing = threading.Lock()
        self._gone = threading.Event()
        self._answers: "queue.SimpleQueue[tuple[str, Answer]]" = queue.SimpleQueue()
        self._view: Dict[str, Any] = {}
        threading.Thread(target=self._read, args=(from_shell,), daemon=True).start()

    @classmethod
    def start(cls) -> "Menu":
        """On our own input and output.

        They are taken away from everything else: a program that we start would
        read the answers, or write into the pages.
        """
        from_shell, to_shell = os.dup(0), os.dup(1)
        nothing = os.open(os.devnull, os.O_RDONLY)
        os.dup2(nothing, 0)
        os.close(nothing)
        os.dup2(2, 1)
        return cls(from_shell, to_shell)

    @property
    def open(self) -> bool:
        return not self._gone.is_set()

    @property
    def page_id(self) -> str:
        return str(self._view.get("id") or "")

    # ---- To the shell. Without a window it does nothing

    def _send(self, name: str, value: Any) -> None:
        # Names of files can have bytes that are no text
        line = json.dumps({name: value}, ensure_ascii=False).encode("utf-8", "replace") + b"\n"
        with self._writing:
            if not self.open:
                return
            try:
                while line:
                    line = line[os.write(self._to, line):]
            except OSError:
                self._end()

    def show(self, view: Dict[str, Any], rows: Optional[Sequence[Dict[str, Any]]] = None) -> None:
        """A page, or with the `id` of the one that is there, a change of it."""
        # An empty line of text would still take its place
        view = {name: value for name, value in view.items() if value not in (None, "")}
        # Those are said once, or a change would move the selection again
        self._view = {name: value for name, value in view.items() if name not in ("select", "query")}
        self._send("view", view)
        if rows is not None:
            self.set(rows)

    def change(self, **fields: Any) -> None:
        """Only these fields of the page. `None` takes one away."""
        self.show({**self._view, **fields})

    def set(self, rows: Sequence[Dict[str, Any]]) -> None:
        self._send("set", list(rows))

    def error(self, text: str) -> None:
        self._send("error", {"text": text})

    def note(self, text: str) -> None:
        self._send("note", {"text": text})

    def close(self) -> None:
        """Returns when the window is gone, so what opens next gets the keyboard."""
        self._send("close", {})
        self._gone.wait(1.0)

    # ---- What comes back

    def page(self, view: Dict[str, Any], rows: Sequence[Dict[str, Any]] = ()) -> Answer:
        """Shows a page and waits for what the user does with it."""
        self.show(view, rows)
        while True:
            answer = self.wait()
            if answer is not None and answer.kind != "news":
                return answer

    def wait(self, timeout: Optional[float] = None) -> Optional[Answer]:
        """The next answer, or None after `timeout` seconds."""
        until = None if timeout is None else time.monotonic() + timeout
        while True:
            try:
                view, answer = self._answers.get(timeout=None if until is None else max(0.0, until - time.monotonic()))
            except queue.Empty:
                return None
            # A key that was pressed before the page changed was meant for the old one
            if view and view != self.page_id:
                continue
            return answer

    def news(self, name: str, value: Any = None) -> None:
        """For `wait`, from another thread."""
        self._answers.put(("", Answer("news", name, value=value)))

    def job(self, name: str, work: Callable[[], Any]) -> threading.Thread:
        """Runs in a thread. What it returns, or the exception, comes as `news`.

        Python does not end before it, also if the window is gone by then.
        """
        def run() -> None:
            try:
                value = work()
            except Exception as error:
                value = error
            self.news(name, value)

        thread = threading.Thread(target=run)
        thread.start()
        return thread

    def _end(self) -> None:
        if self.open:
            self._gone.set()
            self._answers.put(("", Answer("closed")))

    def _read(self, from_shell: int) -> None:
        # Not a file object: Python would wait for its lock when it ends
        rest = b""
        while self.open:
            try:
                data = os.read(from_shell, 65536)
            except OSError:
                data = b""
            if not data:
                break
            *lines, rest = (rest + data).split(b"\n")
            for line in lines:
                self._take(line)
        self._end()

    def _take(self, line: bytes) -> None:
        try:
            message = json.loads(line)
        except ValueError:
            return
        if not isinstance(message, dict):
            return
        for kind, value in message.items():
            if kind == "closed":
                self._end()
            elif kind in ("pick", "submit", "back", "query") and isinstance(value, dict):
                text = value.get("query" if kind == "pick" else "text") or ""
                answer = Answer(kind, value.get("id") or "", value.get("action") or "", text)
                self._answers.put((value.get("view") or "", answer))


class Lock:
    """What only one process can do at a time. `with` says whether it is us."""

    def __init__(self, path: Path) -> None:
        self._path = path
        self._file: Optional[IO[str]] = None

    def take(self) -> bool:
        if self._file is None:
            file = open(self._path, "w", encoding="utf-8")
            try:
                fcntl.flock(file.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                file.close()
                return False
            self._file = file
        return True

    def free(self) -> None:
        if self._file is not None:
            self._file.close()
            self._file = None

    def __enter__(self) -> bool:
        return self.take()

    def __exit__(self, *_error: object) -> None:
        self.free()


def plain(text: str) -> str:
    """One line without control characters: names come from anywhere."""
    return " ".join("".join(c if c.isprintable() else " " for c in text).split())


def row(name: str, title: str, icon: str, **more: Any) -> Dict[str, Any]:
    """`icon` is a name in icons.json of the shell. What is empty is left out."""
    fields = {key: plain(value) if isinstance(value, str) else value for key, value in more.items() if value}
    return {"id": name, "title": plain(title), "icon": {"name": icon}, **fields}


def tiles(columns: int) -> Dict[str, Any]:
    """The part of a view that says so. Names of devices and documents are long, so a title has two lines."""
    return {"layout": "tiles", "columns": columns, "lines": 2}


def size(count: float) -> str:
    """Of files, as phones and tablets say it: in thousands."""
    for unit in ("bytes", "KB", "MB"):
        if count < 1000:
            return f"{count:.0f} {unit}" if unit != "MB" else f"{count:.1f} MB"
        count /= 1000
    return f"{count:.1f} GB" if count < 1000 else f"{count / 1000:.1f} TB"


class Speed:
    """Bytes in a second, over the last few seconds."""

    LAST = 3.0
    STALLED = 1.5

    def __init__(self) -> None:
        self._seen: List[Tuple[float, float]] = []

    def add(self, sent: float) -> None:
        now = time.monotonic()
        if self._seen and sent < self._seen[-1][1]:
            self._seen = []
        if not self._seen or sent > self._seen[-1][1]:
            self._seen.append((now, sent))
        while len(self._seen) > 2 and now - self._seen[0][0] > self.LAST:
            self._seen.pop(0)

    @property
    def stalled(self) -> bool:
        return bool(self._seen) and time.monotonic() - self._seen[-1][0] > self.STALLED

    @property
    def rate(self) -> float:
        """0 while that would be a guess."""
        if len(self._seen) < 2 or self._seen[-1][0] - self._seen[0][0] < 0.5:
            return 0.0
        (begin, first), (end, last) = self._seen[0], self._seen[-1]
        return (last - first) / (end - begin)


class Sending:
    """Something on its way to a device or from it, which can take longer than the window is open.

    The process that sends it draws the page with `start`, and goes on without
    a window. It writes how far it is to a file, so a menu that is opened
    meanwhile shows the same page with `join`. The state is a dictionary:

    `title`  what it is, `caption` where it goes
    `says`   what happens now, in words
    `sent`   bytes that really have left (or arrived), if that is known
    `total`  all of them, if that is known
    `files`  for several: `name`, `state` ("", "now", "done" or "failed") and `note`
    `end`    "", and then "done", "declined", "failed" or "cancelled" with a `message`
    """

    # Each change is drawn, but bytes only this often
    DRAWS = 0.1
    WRITES = 0.25
    TELLS = 1.0
    # A good end is shown for this long
    SHOWN = 1.8

    def __init__(self, menu: Menu, directory: Path, view: Dict[str, Any], tell: Callable[[Dict[str, Any], str], None]) -> None:
        """`view` is what all pages of the menu have. `tell` is for a notification: the state and `line` of it."""
        self.menu = menu
        self.state: Dict[str, Any] = {}
        self.ours = False
        self.finished = False
        self._view = view
        self._tell = tell
        self._path = directory / "sending.json"
        self._watched = directory / "sending.watched"
        self._lock = Lock(directory / "sending.lock")
        self._changing = threading.Lock()
        self._cancelled = threading.Event()
        self._stop: Callable[[], None] = lambda: None
        self._speed = Speed()
        self._drawn = self._written = 0.0
        self._told = -self.TELLS
        self._ended: Optional[float] = None

    # ---- For the one that sends

    def start(self, state: Dict[str, Any], work: Callable[[], Tuple[str, str]]) -> bool:
        """`work` runs in a thread, calls `update`, and returns how it ends. False if something is on its way already."""
        if not self._lock.take():
            return False
        self.ours, self.finished, self._ended, self._speed = True, False, None, Speed()
        self._drawn = self._written = 0.0
        self._told = -self.TELLS
        self._cancelled.clear()
        self._stop = lambda: None
        initial = {"end": "", "message": "", "says": "", **state, "pid": os.getpid()}
        if "files" in initial and isinstance(initial["files"], list):
            initial["files"] = [dict(f) for f in initial["files"]]
        self.state = initial
        if threading.current_thread() is threading.main_thread():
            signal.signal(signal.SIGTERM, lambda *_: self.cancel())
        self._write(self.state)

        def run() -> None:
            try:
                end, message = work()
            except Exception as error:
                end, message = "failed", str(error) or type(error).__name__
            if self._cancelled.is_set() and end != "done":
                end, message = "cancelled", "Cancelled"
            self.update(end=end, message=message, says="")
            self._lock.free()

        threading.Thread(target=run).start()
        return True

    def update(self, **fields: Any) -> None:
        """From any thread. A field that is None goes away."""
        with self._changing:
            next_fields = dict(fields)
            if "files" in next_fields and isinstance(next_fields["files"], list):
                next_fields["files"] = [dict(f) for f in next_fields["files"]]
            step = "files" in next_fields or any(
                self.state.get(name) != value for name, value in next_fields.items() if name not in ("sent", "rate")
            )
            new_state = {**self.state, **next_fields}
            if new_state.get("sent") is not None:
                self._speed.add(new_state["sent"])
                new_state["rate"] = self._speed.rate
            else:
                self._speed = Speed()
                new_state.pop("rate", None)
            self.state = new_state
            now = time.monotonic()
            if step or now - self._written >= self.WRITES:
                self._write(new_state)
            if not step and now - self._drawn < self.DRAWS:
                return
            self._drawn = now
        self.menu.news("sending")

    def stopper(self, stop: Callable[[], None]) -> None:
        """What `cancel` has to do at the moment."""
        self._stop = stop
        if self._cancelled.is_set():
            stop()

    @property
    def cancelled(self) -> bool:
        return self._cancelled.is_set()

    def _write(self, state: Dict[str, Any]) -> None:
        self._written = time.monotonic()
        new = self._path.with_suffix(".new")
        try:
            new.write_text(json.dumps(state), encoding="utf-8")
            new.replace(self._path)
        except OSError:
            # Only a second window needs it
            pass

    # ---- For a menu that is opened meanwhile

    def join(self) -> bool:
        """Whether another process sends something."""
        if self.ours:
            return False
        if self._lock.take():
            self._lock.free()
            return False
        return self._read()

    def leave(self) -> None:
        """Stops watching another process, so its notifications resume at once."""
        if not self.ours:
            self._watched.unlink(missing_ok=True)

    def _read(self) -> bool:
        try:
            state = json.loads(self._path.read_text(encoding="utf-8"))
            self._watched.touch()
        except (OSError, ValueError):
            return False
        if not isinstance(state, dict):
            return False
        self.state = state
        if state.get("sent") is not None:
            self._speed.add(state["sent"])
        else:
            self._speed = Speed()
        return True

    # ---- For both

    @property
    def runs(self) -> bool:
        return bool(self.state) and not self.state.get("end")

    @property
    def shown(self) -> bool:
        return self.menu.page_id == "sending"

    @property
    def wakes(self) -> Optional[float]:
        """The `timeout` for `wait`, after which `tick` has something to do."""
        return 0.2 if self.runs or self._ended is not None else None

    def cancel(self) -> None:
        self._cancelled.set()
        if self.ours:
            self._stop()
        elif self.runs:
            try:
                os.kill(int(self.state["pid"]), signal.SIGTERM)
            except (OSError, ValueError, KeyError):
                pass

    def part(self, state: Optional[Dict[str, Any]] = None) -> Optional[float]:
        """For `progress`: less than 0 if nobody knows, None if there is nothing to show."""
        state = self.state if state is None else state
        if state.get("end"):
            return 1.0 if state["end"] == "done" else None
        sent, total = state.get("sent"), state.get("total")
        return min(1.0, sent / total) if sent is not None and total else -1.0

    def line(self, state: Optional[Dict[str, Any]] = None) -> str:
        """How far it is, in words."""
        state = self.state if state is None else state
        says = state.get("says") or ""
        sent, total, rate = state.get("sent"), state.get("total"), state.get("rate") or 0.0
        if state.get("end"):
            return state.get("message") or ""
        if sent is None:
            return says
        words = [f"{size(sent)} of {size(total)}" if total else f"{size(sent)} so far"]
        if says:
            return " · ".join([*words, says])
        if self._speed.stalled and not (total and sent >= total):
            words.append("Nothing moves at the moment…")
        elif rate:
            words.append(f"{size(rate)}/s")
            left = (total - sent) / rate if total else 0
            if left >= 1:
                words.append(f"{left:.0f} s left" if left < 90 else f"{left / 60:.0f} min left")
        return " · ".join(words)

    def row(self) -> Dict[str, Any]:
        """For the first page of the menu, while it runs."""
        state = self.state
        part = self.part(state)
        return {**row("sending", state["caption"], state.get("icon") or "upload", subtitle=self.line(state), state=["active"]), "progress": part}

    def show(self, select: bool = True) -> None:
        state = self.state
        part = self.part(state)
        end = state.get("end") or ""
        text = {"done": "chosen", "declined": "failed", "failed": "failed", "cancelled": "cancel"}
        body: Dict[str, Any] = {
            "icon": {"name": text.get(end, state.get("icon") or "upload")},
            "caption": state["caption"],
            "text": plain(state["title"]),
            "detail": self.line(state),
            "state": "urgent" if end in ("declined", "failed") else "active",
        }
        if part is not None:
            body["progress"] = part
        rows = []
        for i, file in enumerate(state.get("files") or []):
            has = "done" if end == "done" else file.get("state")
            own = row(f"file:{i}", file["name"], "document", hint=file.get("note") or "")
            own["icon"] = {"name": {"done": "chosen", "failed": "failed"}.get(has, "document")}
            own["state"] = {"done": ["active"], "failed": ["urgent"]}.get(has, [])
            if has == "now" and part is not None and not end:
                own["progress"] = part
            rows.append(own)
        if not end:
            stop = {"id": "cancel", "label": "Cancel", "confirm": "Cancel the transfer?", "danger": True}
            rows.append({**row("cancel", "Cancel", "cancel"), "actions": [stop]})
        elif end != "done" and self.ours:
            rows.append(row("again", "Try Again", "refresh"))
        percent = f"{part * 100:.0f}%" if part is not None and part >= 0 and not end else ""
        if any(file.get("state") == "now" for file in state.get("files") or []) and part is not None and not end:
            # Each file has a line of its own, and this would only be about one of them
            body.pop("progress", None)
            percent = ""
        self.menu.show({
            **self._view,
            "id": "sending",
            "parent": "main",
            "input": "none",
            "sort": "none",
            "status": percent,
            "body": body,
            **({"select": rows[-1]["id"]} if select and rows else {}),
        }, rows)

    def tick(self) -> None:
        """What was waited for: another process, or the end of a good end."""
        if not self.ours and self.runs:
            free = self._lock.take()
            self._lock.free()
            if not self._read() or free and self.runs:
                self.state = {**self.state, "end": "failed", "message": "It ended without a word"}
            self.changed()
        elif self.shown and self.runs:
            # Also without news: it can have stalled
            self.show(select=False)
        elif self._ended is not None and time.monotonic() - self._ended > self.SHOWN:
            self._ended = None
            if self.shown:
                self.menu.close()

    def changed(self) -> None:
        """After `news`. Draws it, or tells about it if nobody can see it."""
        state = self.state
        end = state.get("end") or ""
        if self.menu.open:
            if self.shown:
                self.show(select=bool(end))
            if end == "done":
                self._ended = time.monotonic()
        if end:
            self.finished = True
            if not self.ours:
                return
        # The first page has it as a row, as long as it runs
        seen = self.menu.open and (self.shown or self.menu.page_id == "main" and not end) or self._is_watched()
        now = time.monotonic()
        if self.ours and not seen and (end or now - self._told >= self.TELLS):
            self._told = now
            self._tell(state, self.line(state))

    def _is_watched(self) -> bool:
        try:
            return time.time() - self._watched.stat().st_mtime < 1.0
        except OSError:
            return False


def web_address(text: str) -> Optional[str]:
    """The URL that was typed, https:// if it has no scheme, or None."""
    url = text.strip()
    if not url.isprintable() or " " in url:
        return None
    if "://" not in url:
        host = url.split("/", 1)[0]
        # `mailto:…` and `me@example.org` are something else, `example.org:8080` is not
        if "." not in host.strip(".") or "@" in host or re.search(r":(?!\d+$)", host):
            return None
        url = f"https://{url}"
    try:
        parts = urllib.parse.urlsplit(url)
        return url if parts.scheme.lower() in ("http", "https") and parts.hostname else None
    except ValueError:
        return None


def hand_over(directory: Path, state: Dict[str, Any]) -> Path:
    """Writes what `wayland-shell menu NAME resume FILE` goes on with."""
    fd, name = tempfile.mkstemp(prefix="resume-", suffix=".json", dir=directory)
    with os.fdopen(fd, "w", encoding="utf-8") as file:
        json.dump(state, file)
    return Path(name)


def take_over(directory: Path, name: str) -> Dict[str, Any]:
    """Reads it, once. Only from there, as the name is from outside."""
    path = directory / Path(name).name
    try:
        text = path.read_text(encoding="utf-8")
        path.unlink()
        state = json.loads(text)
    except (OSError, ValueError):
        return {}
    return state if isinstance(state, dict) else {}


def texts(state: Dict[str, Any], key: str) -> List[str]:
    values = state.get(key)
    return [value for value in values if isinstance(value, str)] if isinstance(values, list) else []


def resume(menu: Sequence[str], state: Path) -> int:
    """Opens the menu again with what `hand_over` wrote, as `MENU… resume FILE`."""
    try:
        code = subprocess.run([*menu, "resume", str(state)], stdin=subprocess.DEVNULL, check=False).returncode
        # The window is there, so its program soon reads it
        until = time.monotonic() + (10.0 if code == 0 else 0.0)
        while state.exists() and time.monotonic() < until:
            time.sleep(0.05)
        return code
    except OSError:
        return 2
    finally:
        state.unlink(missing_ok=True)
