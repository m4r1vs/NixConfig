import json
import os
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

import shell_menu
from testing import Shell

MAIN = {"id": "main", "search": "title"}
ROWS = [shell_menu.row("a", "One", "link"), shell_menu.row("b", "Two", "link", subtitle="x", state=["active"], hint="")]


class MenuTests(unittest.TestCase):
    def setUp(self) -> None:
        self.shell = Shell()
        self.menu = self.shell.menu
        self.addCleanup(lambda: self.menu.open and self.shell.escape())

    def test_a_page_is_what_the_shell_reads(self) -> None:
        self.shell.send("pick", view="main", id="b", action="open", query="tw")
        self.assertEqual(self.menu.page(MAIN, ROWS), ("pick", "b", "open", "tw", None))
        self.shell.until(lambda s: s.rows)
        self.assertEqual([json.dumps(message, ensure_ascii=False) for message in self.shell.log], [
            '{"view": {"id": "main", "search": "title"}}',
            '{"set": [{"id": "a", "title": "One", "icon": {"name": "link"}}, {"id": "b", "title": "Two", "icon": {"name": "link"}, "subtitle": "x", "state": ["active"]}]}',
        ])

    def test_answers(self) -> None:
        self.menu.show(MAIN)
        for message, wanted in [
            (("submit", {"view": "main", "text": "ü 😀"}), ("submit", "", "", "ü 😀", None)),
            (("query", {"view": "main", "text": "a "}), ("query", "", "", "a ", None)),
            (("back", {"view": "main"}), ("back", "", "", "", None)),
            (("pick", {"view": "main", "id": "", "action": "path", "query": "/x"}), ("pick", "", "path", "/x", None)),
        ]:
            self.shell.send(message[0], **message[1])
            self.assertEqual(self.menu.wait(2), wanted)

    def test_what_is_unknown_is_skipped(self) -> None:
        self.menu.show(MAIN)
        self.shell.send("opened", v=1, features=["list"])
        self.shell.send("marked", view="main", ids=["x"])
        os.write(self.shell._to, b"no json\n[1]\n")
        self.assertIsNone(self.menu.wait(0.1))

    def test_a_key_for_the_page_before_does_nothing(self) -> None:
        self.menu.show(MAIN)
        self.shell.send("pick", view="main", id="a", action="open", query="")
        self.shell.send("pick", view="next", id="c", action="open", query="")
        time.sleep(0.05)
        self.assertEqual(self.menu.page({"id": "next"}).id, "c")

    def test_a_change_keeps_the_rest_and_does_not_select_again(self) -> None:
        self.menu.show({**MAIN, "status": "x", "busy": True, "select": "a", "query": "t"})
        self.menu.change(status=None, busy=False)
        self.shell.until(lambda s: len(s.log) == 2)
        self.assertEqual(self.shell.view, {**MAIN, "busy": False})

    def test_jobs(self) -> None:
        self.menu.job("sum", lambda: 1 + 1)
        self.assertEqual(self.menu.wait(2), ("news", "sum", "", "", 2))
        self.menu.job("bad", lambda: 1 // 0)
        self.assertIsInstance(self.menu.wait(2).value, ZeroDivisionError)

    def test_closed_ends_a_wait_and_all_writing(self) -> None:
        threading.Timer(0.05, self.shell.escape).start()
        self.assertEqual(self.menu.page(MAIN).kind, "closed")
        self.assertFalse(self.menu.open)
        self.menu.error("nobody sees this")
        self.menu.news("still", 1)
        self.assertEqual(self.menu.wait(1).kind, "news")
        self.shell.until(lambda s: s.rows == [])
        self.assertEqual(self.shell.error, "")

    def test_close_waits_until_the_window_is_gone(self) -> None:
        threading.Timer(0.05, lambda: self.shell.until(lambda s: s.closed)).start()
        self.menu.close()
        self.assertFalse(self.menu.open)

    def test_a_shell_that_ends_is_like_closed(self) -> None:
        os.close(self.shell._to)
        self.assertEqual(self.menu.wait(2).kind, "closed")

    def test_bytes_that_are_no_text(self) -> None:
        self.menu.show(MAIN, [{"id": "a", "title": os.fsdecode(b"caf\xe9")}])
        self.assertEqual(self.shell.until(lambda s: s.titles()), ["caf?"])


class StartTests(unittest.TestCase):
    def test_what_we_start_cannot_reach_the_shell(self) -> None:
        """And a program that ends while the shell is still there does so at once."""
        code = (
            "import subprocess, shell_menu\n"
            "menu = shell_menu.Menu.start()\n"
            "subprocess.run(['sh', '-c', 'cat; echo noise'])\n"
            "print('noise')\n"
            "menu.show({'id': 'main'})\n"
            "menu.note(menu.wait().id)\n"
        )
        env = {**os.environ, "PYTHONPATH": str(Path(__file__).parent)}
        proc = subprocess.Popen([sys.executable, "-c", code], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
        proc.stdin.write(b'{"pick": {"view": "main", "id": "a"}}\n')
        proc.stdin.flush()
        self.assertEqual(proc.wait(10), 0)
        self.assertEqual(proc.stdout.read(), b'{"view": {"id": "main"}}\n{"note": {"text": "a"}}\n')
        self.assertEqual(sorted(proc.stderr.read().split()), [b"noise", b"noise"])
        for file in (proc.stdin, proc.stdout, proc.stderr):
            file.close()


class HelperTests(unittest.TestCase):
    def test_plain(self) -> None:
        self.assertEqual(shell_menu.plain("a\0b\x1fc\n d\u202e "), "a b c d")
        self.assertEqual(shell_menu.row("x", "a\nb", "link", hint="c\td")["hint"], "c d")

    def test_web_address(self) -> None:
        for typed, url in [
            ("https://example.org/a?b=c#d", "https://example.org/a?b=c#d"),
            (" HTTP://example.org ", "HTTP://example.org"),
            ("example.org", "https://example.org"),
            ("example.org:8080/a:b@c", "https://example.org:8080/a:b@c"),
            ("http://localhost:3000", "http://localhost:3000"),
        ]:
            self.assertEqual(shell_menu.web_address(typed), url)
        for typed in ["", "foo", "a b.c", "ftp://example.org", "file:///etc/hosts", "https://", "http://[", "mailto:me@example.org",
                      "me@example.org", "javascript:alert(1.2)", "--url.x y", ".", "https://a\nb"]:
            self.assertIsNone(shell_menu.web_address(typed), typed)

    def test_tiles_that_the_shell_does_not_cut_off(self) -> None:
        self.assertEqual(shell_menu.tiles(4), {"layout": "tiles", "columns": 3, "lines": 1})
        with mock.patch.object(shell_menu, "TILE_LINES", 2):
            self.assertEqual(shell_menu.tiles(4), {"layout": "tiles", "columns": 4, "lines": 2})

    def test_a_lock_is_for_one(self) -> None:
        with tempfile.TemporaryDirectory() as name:
            one, two = shell_menu.Lock(Path(name) / "lock"), shell_menu.Lock(Path(name) / "lock")
            self.assertTrue(one.take() and one.take())
            with two as ours:
                self.assertFalse(ours)
            self.assertFalse(two.take())
            one.free()
            with two as ours:
                self.assertTrue(ours)
            self.assertTrue(one.take())
            one.free()

    def test_state_is_private_and_read_once(self) -> None:
        with tempfile.TemporaryDirectory() as name:
            directory = Path(name) / "menu"
            directory.mkdir()
            path = shell_menu.hand_over(directory, {"files": ["/a b", "/ü"], "n": 1})
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
            state = shell_menu.take_over(directory, str(path))
            self.assertEqual(shell_menu.texts(state, "files"), ["/a b", "/ü"])
            self.assertEqual(shell_menu.texts(state, "n"), [])
            self.assertEqual(shell_menu.take_over(directory, str(path)), {})
            (Path(name) / "other.json").write_text("{}", encoding="utf-8")
            self.assertEqual(shell_menu.take_over(directory, f"{name}/other.json"), {})
            self.assertTrue((Path(name) / "other.json").exists())


if __name__ == "__main__":
    unittest.main()
