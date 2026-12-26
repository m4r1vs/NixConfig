import importlib.util
import json
import tempfile
import unittest
from pathlib import Path
from unittest import mock


def _load_rows():
    path = Path(__file__).with_name("rows.py")
    spec = importlib.util.spec_from_file_location("rofi_cliphist_rows", path)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


rows = _load_rows()


def text_row(text, complete=True):
    return rows.text_row(text if isinstance(text, bytes) else text.encode(), complete)


class TextTests(unittest.TestCase):
    def test_code_keeps_its_lines_without_common_indentation(self) -> None:
        row = text_row("\t\tif (ready) {\r\n\t\t\tstart();\r\n\t\t}\n\n")
        self.assertIn("JetBrainsMono", row.markup)
        self.assertIn("if (ready) {&#10;    start();&#10;}</span>", row.markup)

    def test_code_copied_from_within_its_first_line(self) -> None:
        row = text_row("if (ready) {\n        start();\n    }")
        self.assertIn("if (ready) {&#10;    start();&#10;}", row.markup)

        row = text_row("def lamp(xs):\n    y = xs[0]\n    return y")
        self.assertIn("def lamp(xs):&#10;    y = xs[0]&#10;    return y", row.markup)

    def test_code_is_cut_with_an_ellipsis(self) -> None:
        row = text_row("\n".join(f"call({n});" for n in range(20)))
        self.assertIn("call(7); …", row.markup)
        self.assertNotIn("call(8)", row.markup)
        self.assertIn("call(19)", row.search)
        long = text_row("x = 1;\ny = '" + "a" * 200 + "';")
        self.assertIn("a…", long.markup)

    def test_prose_is_not_code(self) -> None:
        for text in ("Hello Violet,\n\nsee you at nine.\nBring the lamp, please.", "- milk\n- bread\n- tea", "Pier three, 09:40"):
            self.assertNotIn("JetBrains", text_row(text).markup, text)
        for text in ("SELECT a\nFROM b\nWHERE c > 1", "nix build .#lamp", "a:\n  b: 1\n  c: 2", "git log --oneline | head"):
            self.assertIn("JetBrains", text_row(text).markup, text)

    def test_long_prose_is_cut_but_can_be_searched(self) -> None:
        row = text_row("violet stone " * 200 + "harbour")
        self.assertTrue(row.markup.endswith("…</span>"))
        self.assertLess(len(row.markup), 900)
        self.assertIn("harbour", row.search)

    def test_markup_and_control_characters(self) -> None:
        row = text_row("<b>a & b</b>\x1f\x07 end")
        self.assertIn("&lt;b&gt;a &amp; b&lt;/b&gt; end", row.markup)
        self.assertEqual(row.line().count("\0"), 1)
        self.assertEqual(row.line().split("\x1f"), [" \0display", row.markup, "meta", row.search])
        self.assertNotIn("\n", text_row("a\nb\r\nc\n\n\nd").line())

    def test_invalid_utf8_and_binary(self) -> None:
        self.assertIn("Gr\ufffd\ufffde", text_row("Grüße".encode("latin-1")).markup)
        self.assertIn("Binary data", text_row(b"PK\0\1").markup)
        self.assertIn("quarterly figures", text_row(b"\0\1quarterly  figures\0").search)
        # Cut within a character
        self.assertNotIn("\ufffd", text_row("aß".encode()[:2], complete=False).markup)

    def test_links_and_files(self) -> None:
        self.assertEqual(text_row("https://example.org/a\n").glyph, rows.LINK)
        row = text_row("file:///home/lab/Some%20Paper.pdf\r\nfile:///home/lab/b.txt\r\n")
        self.assertEqual(row.glyph, rows.FILE)
        self.assertIn("Some Paper.pdf and 1 more", row.markup)
        self.assertIn("Some Paper.pdf", row.search)

    def test_nothing_visible(self) -> None:
        self.assertIn("Only spaces", text_row(" \n\t\n").markup)


class DirectoryTests(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)

    def test_color_gets_a_swatch(self) -> None:
        with mock.patch.object(rows, "decode", return_value=(b"#A02f6f\n", True)):
            row = rows.make_row(self.dir, "1", "#A02f6f")
        self.assertIn('fill="#A02f6f"', Path(row.icon).read_text())

    def test_text_that_looks_like_an_image_in_the_list(self) -> None:
        text = "[[ binary data 2 MiB png 1920x1080 ]]"
        with mock.patch.object(rows, "decode", side_effect=lambda _, limit: (text.encode()[:limit], True)):
            self.assertEqual(rows.make_row(self.dir, "1", text).icon, "")

    def test_only_new_entries_are_decoded_and_old_images_deleted(self) -> None:
        (self.dir / "9.png").write_text("gone")
        cache = rows.Cache(self.dir)
        made = []

        def make_line(_, entry, preview):
            made.append(entry)
            return rows.Row(preview, preview, icon=str(self.dir / f"{entry}.png")).line()

        with mock.patch.object(rows, "make_line", side_effect=make_line):
            first = dict(zip("21", rows.ordered([("2", "b"), ("1", "a")], self.dir, cache)))
            cache.save(first)
            (self.dir / "2.png").write_text("used")
            rows.prune(self.dir, first.values())
            again = rows.Cache(self.dir)
            # The id 1 is another entry now
            list(rows.ordered([("3", "c"), ("2", "b"), ("1", "other")], self.dir, again))
        self.assertEqual(sorted(made), ["1", "1", "2", "3"])
        self.assertEqual({path.name for path in self.dir.iterdir()}, {"rows.json", "2.png"})

    def test_cache_of_another_version_is_ignored(self) -> None:
        (self.dir / "rows.json").write_text(json.dumps({"by": "old", "rows": {"1": ["a", "b"]}}))
        self.assertIsNone(rows.Cache(self.dir).get("1", "a"))


if __name__ == "__main__":
    unittest.main()
