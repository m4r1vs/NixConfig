import contextlib
import importlib.util
import io
import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock


def _load_ctl():
    path = Path(__file__).with_name("ctl.py")
    spec = importlib.util.spec_from_file_location("stremio_ctl", path)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


ctl = _load_ctl()

SRT = "1\r\n00:00:01,500 --> 00:00:02,000\r\n<i>Hello,</i>\r\nfriend.\r\n\r\n2\r\n01:02:03,000 --> 01:02:04,000\r\n{\\an8}That&#39;s lame.\r\n"
VTT = "WEBVTT note\n\n00:04.120 --> 00:05.000 align:start\nHi &amp; welcome\n"
TTML = """<?xml version="1.0"?><tt:tt xmlns:tt="http://www.w3.org/ns/ttml"><tt:body><tt:div>
<tt:p begin="{0}:00:03.500" end="{0}:00:05.000"><tt:span>Guten</tt:span><tt:br/><tt:span>Abend</tt:span></tt:p>
</tt:div></tt:body></tt:tt>"""


class Subtitles(unittest.TestCase):
    def test_srt_vtt_and_ttml(self):
        self.assertEqual(ctl.parse_subtitles(SRT.encode()), [(1.5, 2.0, "Hello, friend."), (3723.0, 3724.0, "That's lame.")])
        self.assertEqual(ctl.parse_subtitles(VTT.encode()), [(4.12, 5.0, "Hi & welcome")])
        for hour in ("00", "10"):
            self.assertEqual(ctl.parse_subtitles(TTML.format(hour).encode("utf-8-sig")), [(3.5, 5.0, "Guten Abend")])

    def test_old_encoding_and_garbage(self):
        raw = "1\n00:00:01,0 --> 00:00:02,0\nSchöne Grüße\n".encode("cp1252")
        self.assertEqual(ctl.parse_subtitles(raw)[0][2], "Schöne Grüße")
        for bad in (b"<html>404</html>", b"", b"<?xml version='1.0'?><!DOCTYPE x><tt></tt>", b"<?xml version='1.0'?><tt>"):
            with self.assertRaises(ctl.CtlError):
                ctl.parse_subtitles(bad)

    def test_paragraphs_keep_times_and_drop_repeats(self):
        cues = [(0, 1, "a"), (1, 2, "a"), (2, 3, "b"), (40, 41, "c")]
        self.assertEqual(ctl.render(cues), "[0:00:00] a b\n[0:00:40] c\n")

    def test_find_spans_cues_and_counts_once(self):
        cues = [(0, 1, "x"), (5, 6, "I am talking to"), (7, 8, "an imaginary person"), (9, 10, "y"), (11, 12, "z")]
        hits, text = ctl.find_in(cues, "talking to an imaginary", 0)
        self.assertEqual((hits, text), (1, "[0:00:05] I am talking to\n[0:00:07] an imaginary person\n"))
        self.assertEqual(ctl.find_in(cues, "imaginary person", 0)[0], 1)

    def test_clock(self):
        self.assertEqual([ctl.parse_clock(v) for v in ("90", "1:30", "1:00:05")], [90, 90, 3605])
        self.assertEqual(ctl.clock(3605.9), "1:00:05")


class Commands(unittest.TestCase):
    def run_ctl(self, *argv):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = ctl.main(list(argv))
        return code, out.getvalue(), err.getvalue()

    def progress(self, **changes):
        entry = {"id": "tt1", "type": "series", "name": "Show", "times_watched": 0, "last_watched": "2026-12-30T20:00:00.000Z",
                 "season": 2, "episode": 1, "position_seconds": 60, "duration_seconds": 3000, **changes}
        return mock.patch.object(ctl, "progress_of", return_value=[entry])

    def recap(self, **changes):
        videos = [{"season": s, "episode": e} for s, e in ((0, 1), (1, 1), (1, 2), (2, 1), (2, 2))]
        cues = [(10, 11, "early"), (70, 71, "SPOILER")]
        with tempfile.TemporaryDirectory() as folder, self.progress(**changes), \
                mock.patch.object(ctl, "title_meta", return_value={"videos": videos}), \
                mock.patch.object(ctl, "fetch_cues", return_value=(cues, "eng")) as fetch, \
                mock.patch.dict(os.environ, {"HEY_COMPUTER_ARTIFACTS_DIR": folder}):
            code, out, err = self.run_ctl("recap", "tt1", "--episodes", "1")
            files = {path.name[:15]: path.read_text() for path in Path(folder).iterdir()}
        return code, out, [call.args[1:3] for call in fetch.call_args_list], files

    def test_recap_stops_at_the_position(self):
        code, _, fetched, files = self.recap()
        self.assertEqual(code, 0)
        self.assertEqual(fetched, [(1, 2), (2, 1)])
        self.assertIn("SPOILER", files["subs-tt1-s01e02"])
        self.assertEqual(files["subs-tt1-s02e01"], "[0:00:10] early\n")

    def test_recap_does_not_fetch_an_episode_that_was_not_started(self):
        _, out, fetched, _ = self.recap(position_seconds=0)
        self.assertEqual(fetched, [(1, 2)])
        self.assertIn("2:1  not started", out)

    def test_info_does_not_take_a_wrong_film_for_a_series(self):
        def answer(url, **_):
            if "/series/" in url:
                return {"meta": {"id": "tt4158110", "name": "Mr. Robot", "videos": [{"season": 1, "episode": 1}]}}
            return {"meta": {"id": "tt4158110", "name": "Dogora"}}
        with mock.patch.object(ctl, "get_json", side_effect=answer):
            self.assertEqual(ctl.title_meta("tt4158110")["name"], "Mr. Robot")

    def test_info_prefers_the_answer_without_a_redirect(self):
        def answer(url, follow=True, **_):
            if "/movie/" in url:
                return {"meta": {"id": "tt0137523", "name": "Fight Club"}}
            if not follow:
                raise ctl.CtlError("HTTP 307")
            return {"meta": {"id": "tt0137523", "name": "Something else", "videos": [{"season": 1, "episode": 1}]}}
        with mock.patch.object(ctl, "get_json", side_effect=answer):
            self.assertEqual(ctl.title_meta("tt0137523")["name"], "Fight Club")

    def test_watched_titles_and_ratings(self):
        item = {"id": "tt1", "type": "movie", "name": "X", "release_info": None, "runtime": None, "genres": [], "status": "watched",
                "note": None, "watched_at": None, "rating": 9, "liked": True}
        with mock.patch.object(ctl, "title_meta", return_value={"type": "movie"}), \
                mock.patch.object(ctl, "api", return_value={"added": True, "resolved": True, "item": item}) as api:
            self.assertIn("watched (date unknown), ★★★★½ ♥", self.run_ctl("add", "tt1", "--watched")[1])
            self.assertEqual(api.call_args.args[2], {"id": "tt1", "type": "movie", "note": None, "status": "watched", "watched_at": None})
            self.run_ctl("add", "tt1", "--on", "2026-10-08")
            self.assertEqual(api.call_args.args[2]["watched_at"], "2026-10-08")
            self.run_ctl("rate", "tt1", "4.5", "--no-like")
            self.assertEqual(api.call_args.args[2], {"rating": 9, "liked": False})
            self.run_ctl("rate", "tt1", "--like")
            self.assertEqual(api.call_args.args[2], {"liked": True})
            api.reset_mock()
            self.assertIn("give the stars", self.run_ctl("rate", "tt1")[2])
            for wrong in ("0", "5.5", "4.3", "five"):
                with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                    self.run_ctl("rate", "tt1", wrong)
            api.assert_not_called()

    def test_add_finds_the_type_itself(self):
        item = {"id": "x", "type": "series", "name": "X", "release_info": None, "runtime": None, "genres": [], "status": "open", "note": None}
        with mock.patch.object(ctl, "title_meta", return_value={"type": "series"}), \
                mock.patch.object(ctl, "api", return_value={"added": True, "resolved": True, "item": item}) as api:
            self.assertEqual(self.run_ctl("add", "tt4158110:1:2")[0], 0)
            self.assertEqual(api.call_args.args[2], {"id": "tt4158110", "type": "series", "note": None})
            api.reset_mock()
            self.assertIn("is a series", self.run_ctl("add", "tt4158110", "--type", "movie")[2])
            self.assertIn("needs --type", self.run_ctl("add", "mediathek:abc")[2])
            api.assert_not_called()

    def test_status_check_answers_with_the_exit_code(self):
        for library, installed, code in [
            ("ok", True, 0), ("starting", None, 0), ("off", None, 2), ("key_expired", False, 2),
            ("failing", True, 3), ("ok", False, 4), ("failing", False, 4),
        ]:
            with mock.patch.object(ctl, "api", return_value={"library": library, "installed": installed}), self.assertRaises(SystemExit) as end:
                self.run_ctl("status", "--check")
            self.assertEqual(end.exception.code, code)
        with mock.patch.object(ctl, "api", side_effect=ctl.CtlError("down")):
            self.assertEqual(self.run_ctl("status", "--check")[0], 1)

    def test_sync_tells_what_is_waiting(self):
        title = {"id": "tt1", "name": "One", "playing": False}
        data = {"library": "ok", "writes": False, "synced_at": None, "add": [title], "remove": [{**title, "playing": True}], "mark_watched": []}
        with mock.patch.object(ctl, "api", return_value=data):
            out = self.run_ctl("sync")[1]
        self.assertIn("Writing is switched off", out)
        self.assertIn("Add: One  [tt1]\n", out)
        self.assertIn("Remove: One  [tt1], after it has stopped playing", out)
        with mock.patch.object(ctl, "api", return_value={**data, "writes": True, "add": [], "remove": []}):
            self.assertIn("Nothing is waiting", self.run_ctl("sync")[1])

    def test_a_missing_token_is_an_error_without_a_traceback(self):
        with mock.patch.object(ctl, "TOKEN_FILE", "/nonexistent/token"):
            code, _, err = self.run_ctl("list")
        self.assertEqual(code, 1)
        self.assertIn("cannot read the watchlist token", err)


if __name__ == "__main__":
    unittest.main()
