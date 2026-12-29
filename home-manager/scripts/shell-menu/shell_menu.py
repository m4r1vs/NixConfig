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
import subprocess
import tempfile
import threading
import time
import urllib.parse
from pathlib import Path
from typing import IO, Any, Callable, Dict, List, NamedTuple, Optional, Sequence

# Of the title of a tile. The shell makes a tile with more as low as a row of text, and cuts off what is in it. When it
# does not any more (`settle` in its picker.rs), this should be 2, as names of devices and documents are long
TILE_LINES = 1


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
    """The part of a view that says so. With one line for the title there are fewer, or too many would look the same."""
    return {"layout": "tiles", "columns": columns if TILE_LINES > 1 else min(columns, 3), "lines": TILE_LINES}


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
