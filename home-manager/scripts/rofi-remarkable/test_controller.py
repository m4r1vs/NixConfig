import datetime
import importlib.util
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).parent.parent / "shell-menu"))


def _load_controller():
    path = Path(__file__).with_name("controller.py")
    spec = importlib.util.spec_from_file_location("rofi_remarkable_controller", path)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


controller = _load_controller()
ICONS = {"link": {"glyph": "L", "symbol": "link", "color": "blue"}, "folder": {"glyph": "F", "symbol": "folder.fill", "color": "cyan"}}


class RofiTests(unittest.TestCase):
    """What is started on macOS, where DarwinShims plays rofi, with its answers in `self.answers`."""

    def setUp(self) -> None:
        env = {"ROFI_REMARKABLE_ICONS": json.dumps(ICONS), "ROFI_REMARKABLE_ROFI": "rofi"}
        patches = [mock.patch.dict(os.environ, env), mock.patch.object(controller.subprocess, "run", side_effect=self._run)]
        for patch in patches:
            patch.start()
            self.addCleanup(patch.stop)
        self.calls = []
        self.rows = []
        self.answers = []

    def _run(self, cmd, **kwargs):
        self.calls.append(cmd)
        self.rows.append(kwargs["input"].split("\n"))
        answer = self.answers.pop(0)
        return mock.Mock(returncode=1 if answer is None else 0, stdout=f"{answer}\n")

    def test_without_views_as_before(self) -> None:
        self.answers = ["1"]
        rows = [controller.Row("link", "One"), controller.Row("link", "Two")]
        self.assertEqual(controller.run_menu(rows, "Title", mesg="a & b", placeholder="P", width="4em"), 1)
        self.assertEqual(self.calls[0], [
            "rofi", "-dmenu", "-i", "-p", "Title", "-theme-str",
            'entry { placeholder: "P"; }\nwindow { width: 4em; }\nlistview { lines: 2; }', "-format", "i", "-mesg", "a & b",
        ])

    def pick(self, *answers):
        self.answers = list(answers)
        cfg = controller.RemarkableUIConfig("/Reading", "/Inbox", Path("/d"), "~/d")
        with mock.patch.object(controller, "load_cloud_cache", return_value=[{"type": "dir", "path": "/Reading/A & B"}, {"type": "file", "path": "/x"}]):
            return controller.pick_destination_folder(cfg, "/Inbox")

    def test_folder_by_its_path_typed_or_new(self) -> None:
        self.assertEqual(self.pick("/Reading/A & B"), "/Reading/A & B")
        self.assertEqual(self.pick("/Brand/New one"), "/Brand/New one")
        self.assertEqual(self.pick("New / Custom Folder...", "/Typed"), "/Typed")
        self.assertIsNone(self.pick("New / Custom Folder...", None))
        self.assertIsNone(self.pick(None))
        self.assertEqual([line.split("\0")[0] for line in self.rows[0]], ["/Inbox", "/Reading", "/", "/Reading/A & B", "New / Custom Folder..."])

    def test_url_from_clipboard(self) -> None:
        self.answers = ["https://example.org/a", None]
        self.assertEqual(controller.prompt_url("https://example.org/a"), "https://example.org/a")
        self.assertEqual(self.rows[0], ["https://example.org/a"])
        self.assertEqual(self.calls[0][-2:], ["-mesg", "Press Enter to send clipboard URL, or paste/type another URL"])
        self.assertIsNone(controller.prompt_url())
        self.assertIn("listview { enabled: false; }", self.calls[1][6])


class RowTests(unittest.TestCase):
    def test_rows_of_darwin(self) -> None:
        with mock.patch.dict(os.environ, {"ROFI_REMARKABLE_ICONS": json.dumps(ICONS)}):
            self.assertEqual(controller.Row("link", "One", "two").line(), "One\0icon\x1flink\x1fcolor\x1fblue\x1fhint\x1ftwo")


class CommandTests(unittest.TestCase):
    """What needs a window opens it in the shell, on Linux, and nothing else changes."""

    def run_main(self, *args, menu="/menu", tab=None, paired=True):
        env = {"ROFI_REMARKABLE_MENU": menu} if menu else {}
        self.did = []

        def did(name):
            return lambda *values, **_named: self.did.append((name, *values)) or 0

        names = ["cmd_send_web", "cmd_send_files", "cmd_browse", "cmd_menu", "cmd_refresh", "send_url_with_notifications", "send_browser_tab_with_notifications", "notify_with_actions"]
        with (
            tempfile.TemporaryDirectory() as runtime,
            mock.patch.dict(os.environ, {**env, "XDG_RUNTIME_DIR": runtime}),
            mock.patch.multiple(controller, get_live_browser_tab=lambda: tab, has_rmapi_credentials=lambda: paired, **{name: did(name) for name in names}),
            mock.patch.object(controller.os, "execvp", side_effect=lambda _file, argv: self.did.append(argv) or 0),
        ):
            if not menu:
                os.environ.pop("ROFI_REMARKABLE_MENU", None)
            controller.main(list(args))
        return [call if isinstance(call, list) else call[0] for call in self.did]

    def test_linux(self) -> None:
        opens = ["/menu", "remarkable"]
        self.assertEqual(self.run_main(), [opens])
        self.assertEqual(self.run_main("browse"), [[*opens, "browse"]])
        self.assertEqual(self.run_main("send-files"), [[*opens, "send-files"]])
        self.assertEqual(self.run_main("send-web"), [[*opens, "send-web"]])
        self.assertEqual(self.run_main("send-web", tab={"url": "https://example.org"}), ["send_browser_tab_with_notifications"])
        self.assertEqual(self.run_main("send-web", "https://example.org"), ["send_url_with_notifications"])
        self.assertEqual(self.run_main("send-web", "https://example.org", paired=False), ["notify_with_actions"])
        self.assertEqual(self.run_main("refresh"), ["cmd_refresh"])

    def test_darwin(self) -> None:
        for args, wanted in [([], "cmd_menu"), (["menu"], "cmd_menu"), (["browse"], "cmd_browse"), (["send-files"], "cmd_send_files"),
                             (["send-web"], "cmd_send_web"), (["send-web", "x"], "cmd_send_web"), (["refresh"], "cmd_refresh")]:
            self.assertEqual(self.run_main(*args, menu=None), [wanted])


class SinceTests(unittest.TestCase):
    def test_since_buckets(self) -> None:
        tz = datetime.timezone.utc
        now = datetime.datetime(2026, 6, 15, 14, 30, tzinfo=tz)
        self.assertEqual(controller.since(now - datetime.timedelta(seconds=30), now), ("Today", "Just now"))
        self.assertEqual(controller.since(now - datetime.timedelta(minutes=25), now), ("Today", "25 min ago"))
        self.assertEqual(controller.since(now - datetime.timedelta(hours=3), now), ("Today", "11:30"))
        self.assertEqual(controller.since(now - datetime.timedelta(days=1), now), ("This week", "Yesterday"))
        self.assertEqual(controller.since(now - datetime.timedelta(days=3), now), ("This week", "Friday"))
        self.assertEqual(controller.since(now - datetime.timedelta(days=12), now), ("This month", "3 Jun"))
        self.assertEqual(controller.since(now - datetime.timedelta(days=60), now), ("Older", "16 Apr"))
        self.assertEqual(controller.since(datetime.datetime(2025, 11, 5, 10, 0, tzinfo=tz), now), ("Older", "Nov 2025"))


if __name__ == "__main__":
    unittest.main()
