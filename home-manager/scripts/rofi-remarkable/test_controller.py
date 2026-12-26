import importlib.util
import json
import os
import sys
import unittest
from pathlib import Path
from unittest import mock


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
    """What is started, with the answers of rofi in `self.answers`."""

    def setUp(self) -> None:
        env = {"ROFI_REMARKABLE_ICONS": json.dumps(ICONS), "ROFI_REMARKABLE_VIEW_ARGS": "/view-args", "ROFI_REMARKABLE_ROFI": "rofi"}
        patches = [mock.patch.dict(os.environ, env), mock.patch.object(controller.subprocess, "run", side_effect=self._run)]
        for patch in patches:
            patch.start()
            self.addCleanup(patch.stop)
        self.calls = []
        self.rows = []
        self.answers = []

    def _run(self, cmd, **kwargs):
        if cmd[0] == "/view-args":
            return mock.Mock(returncode=0, stdout=f"-theme\n/{cmd[1]}.rasi\n-theme-str\nwindow {{ y-offset: 1px; }}\n")
        self.calls.append(cmd)
        self.rows.append(kwargs["input"].split("\n"))
        answer = self.answers.pop(0)
        return mock.Mock(returncode=1 if answer is None else 0, stdout=f"{answer}\n")

    def pick(self, *answers):
        self.answers = list(answers)
        return controller._pick_folder_shape(["/Inbox", "/", "/Reading/A & B"], "/Inbox")

    def test_view_and_message(self) -> None:
        self.answers = ["0"]
        self.assertEqual(controller.run_menu([controller.Row("link", "One")], "x", mesg="/A & <B>", view="remarkable-format"), 0)
        self.assertEqual(self.calls[0], [
            "rofi", "-dmenu", "-i", "-theme", "/remarkable-format.rasi", "-theme-str", "window { y-offset: 1px; }",
            "-format", "i", "-mesg", "/A &amp; &lt;B&gt;",
        ])

    def test_without_views_as_before(self) -> None:
        del os.environ["ROFI_REMARKABLE_VIEW_ARGS"]
        self.answers = ["1"]
        rows = [controller.Row("link", "One"), controller.Row("link", "Two")]
        self.assertEqual(controller.run_menu(rows, "Title", mesg="a & b", placeholder="P", width="4em"), 1)
        self.assertEqual(self.calls[0], [
            "rofi", "-dmenu", "-i", "-p", "Title", "-theme-str",
            'entry { placeholder: "P"; }\nwindow { width: 4em; }\nlistview { lines: 2; }', "-format", "i", "-mesg", "a & b",
        ])

    def test_folder_by_index_typed_or_new(self) -> None:
        self.assertEqual(self.pick("2"), "/Reading/A & B")
        self.assertEqual(self.pick("2 read"), "/Reading/A & B")
        self.assertEqual(self.pick("-1 /Brand/New one"), "/Brand/New one")
        self.assertEqual(self.pick("3", "/Typed"), "/Typed")
        self.assertIsNone(self.pick("3", None))
        self.assertIsNone(self.pick(None))

    def test_folder_rows(self) -> None:
        self.pick(None)
        self.assertEqual(self.rows[0][0], "Inbox\0glyph\x1fF\x1fhint\x1f/ • Default\x1fmeta\x1f/ • Default /Inbox\x1factive\x1ftrue")
        self.assertTrue(self.rows[0][1].startswith("/\0"))
        self.assertTrue(self.rows[0][2].startswith("A & B\0"))

    def test_url_from_clipboard(self) -> None:
        self.answers = ["https://example.org/a", None]
        self.assertEqual(controller.prompt_url("https://example.org/a"), "https://example.org/a")
        self.assertIn("/remarkable-url.rasi", self.calls[0])
        self.assertIsNone(controller.prompt_url())
        self.assertIn("/remarkable-url-note.rasi", self.calls[1])


class RowTests(unittest.TestCase):
    def setUp(self) -> None:
        patch = mock.patch.dict(os.environ, {"ROFI_REMARKABLE_ICONS": json.dumps(ICONS)})
        patch.start()
        self.addCleanup(patch.stop)

    def test_sheet(self) -> None:
        self.assertEqual(controller.Sheet("/Reading/On Slowness", True).line(), "On Slowness\0glyph\x1f★ /Reading\x1fmeta\x1f/Reading/On Slowness")
        long = controller.Sheet("/" + "word " * 20).line()
        self.assertIn("…\0glyph\x1f/\x1f", long)

    def test_darwin_rows_have_no_states(self) -> None:
        row = controller.Row("link", "One", "two", state="active", search="three")
        with mock.patch.object(sys, "platform", "darwin"):
            self.assertEqual(row.line(), "One\0icon\x1flink\x1fcolor\x1fblue\x1fhint\x1ftwo")


if __name__ == "__main__":
    unittest.main()
