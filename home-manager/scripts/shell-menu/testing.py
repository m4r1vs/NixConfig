"""For the tests of the menus: a shell without a window, and fake programs."""

import json
import os
import pwd
import queue
import shlex
import sys
import threading
import time
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional

import shell_menu


def assert_isolated() -> None:
    """Ends the tests with 97 where a back end could reach the real devices or files.

    They run in pkgs/menus/test/isolated.sh, see test.sh next to this file.
    """
    real = Path(pwd.getpwuid(os.getuid()).pw_dir)
    home = Path(os.environ.get("HOME") or real)
    if os.environ.get("ISOLATED") != "1" or home == real and home.is_dir() and any(home.iterdir()):
        print("refusing to run: this test starts programs, use shell-menu/test.sh", file=sys.stderr, flush=True)
        os._exit(97)


class Shell:
    """The other end of a `Menu`. It keeps the page as the user would see it."""

    def __init__(self) -> None:
        ours, self._to = os.pipe()
        self._from, theirs = os.pipe()
        self.menu = shell_menu.Menu(ours, theirs)
        self.view: Dict[str, Any] = {}
        self.rows: List[Dict[str, Any]] = []
        self.error = self.note = ""
        self.closed = False
        self._complete = False
        self._messages: "queue.SimpleQueue[Dict[str, Any]]" = queue.SimpleQueue()
        self.log: List[Dict[str, Any]] = []
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self) -> None:
        with os.fdopen(self._from, encoding="utf-8") as lines:
            for line in lines:
                self._messages.put(json.loads(line))

    def _take(self, message: Dict[str, Any]) -> None:
        self.log.append(message)
        (kind, value), = message.items()
        if kind == "view":
            if value["id"] != self.view.get("id"):
                self.rows, self.error, self.note = [], "", ""
            self.view = value
            # `Menu.show` sends its rows right after it
            self._complete = value.get("layout") in ("text", "prompt")
        elif kind == "set":
            self.rows, self._complete = value, True
        elif kind == "error":
            self.error = value["text"]
        elif kind == "note":
            self.error, self.note = "", value["text"]
        elif kind == "close":
            self.closed = True
            self.send("closed", reason="picked")

    def until(self, what: Callable[["Shell"], Any], limit: float = 5.0) -> Any:
        """Reads until it is so, and fails with the page that is there if it never is."""
        end = time.monotonic() + limit
        while not (value := what(self)):
            try:
                self._take(self._messages.get(timeout=max(0.0, end - time.monotonic())))
            except queue.Empty:
                raise AssertionError(f"not in {limit} s: {self.view} {self.rows} error={self.error!r}") from None
        return value

    def page(self, name: str, **fields: Any) -> "Shell":
        """Waits for a page whose `id` starts like this, with these fields, and its rows.

        No text is the same as an empty one, which is not sent."""
        self.until(lambda s: s._complete and str(s.view.get("id")).split(":")[0] == name and all((s.view.get(k) or None) == (v or None) for k, v in fields.items()))
        return self

    def titles(self) -> List[str]:
        return [row["title"] for row in self.rows]

    def row(self, title: str) -> Optional[Dict[str, Any]]:
        return next((row for row in self.rows if row["title"] == title), None)

    def send(self, kind: str, **fields: Any) -> None:
        os.write(self._to, json.dumps({kind: fields}).encode() + b"\n")

    def pick(self, title: str, action: Optional[str] = None) -> None:
        """Enter on the row with this title, or a named action of it, once it is there and can be used."""
        row = self.until(lambda s: (found := s.row(title)) and not {"busy", "disabled"} & set(found.get("state", [])) and found)
        self.error = ""
        chosen = action or (row.get("actions") or [{"id": "open"}])[0]["id"]
        self.send("pick", view=self.view["id"], id=row["id"], action=chosen, query="")

    def type(self, text: str) -> None:
        """Ctrl+Enter on typed text, or Enter in a field."""
        self.error = ""
        if self.view.get("input") == "text":
            self.send("submit", view=self.view["id"], text=text)
            return
        if self.view.get("input") == "query":
            self.send("query", view=self.view["id"], text=text)
        if "other" in self.view:
            self.send("pick", view=self.view["id"], id="", action=self.view["other"]["id"], query=text)

    def back(self) -> None:
        self.send("back", view=self.view["id"])

    def escape(self) -> None:
        if not self.closed:
            self.closed = True
            self.send("closed", reason="cancelled")
            os.close(self._to)


def fake(directory: Path, name: str, script: str = "") -> str:
    """A program that writes its arguments to NAME.log, for `calls`, and then runs this."""
    path = directory / name
    log = shlex.quote(str(directory / f"{name}.log"))
    path.write_text(f"""#!{os.path.realpath("/bin/sh")}
end=$(printf '\\036')
printf '%s\\037' "$@" "$end" >>{log}
{script}
""", encoding="utf-8")
    path.chmod(0o755)
    return str(path)


def calls(directory: Path, name: str) -> List[List[str]]:
    """With which arguments a fake was started, each time."""
    try:
        text = (directory / f"{name}.log").read_text(encoding="utf-8")
    except OSError:
        return []
    return [call.split("\037")[:-1] for call in text.split("\036\037")[:-1]]
