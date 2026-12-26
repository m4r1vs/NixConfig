import datetime as dt
import importlib.util
import json
import sqlite3
import tempfile
import unittest
from pathlib import Path
from zoneinfo import ZoneInfo

SCRIPT_PATH = Path(__file__).resolve().parent / "previous-briefs.py"
TZ = ZoneInfo("Europe/Berlin")


def load_module():
    spec = importlib.util.spec_from_file_location("previous_briefs", SCRIPT_PATH)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


def make_db(path: Path, turns: list[tuple[int, str, str, str]]) -> None:
    conn = sqlite3.connect(path)
    conn.execute("CREATE TABLE schedules (id INTEGER PRIMARY KEY, name TEXT)")
    conn.execute(
        """
        CREATE TABLE turns (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            schedule_id INTEGER,
            status TEXT,
            created_at INTEGER,
            answer TEXT,
            widgets_json TEXT
        )
        """
    )
    conn.execute("INSERT INTO schedules (id, name) VALUES (2, 'morning-digest')")
    for sched_id, date_str, answer, widgets_json in turns:
        ts_ms = int(dt.datetime.fromisoformat(f"{date_str}T07:00:00").replace(tzinfo=TZ).timestamp() * 1000)
        conn.execute(
            "INSERT INTO turns (schedule_id, status, created_at, answer, widgets_json) VALUES (?, 'completed', ?, ?, ?)",
            (sched_id, ts_ms, answer, widgets_json),
        )
    conn.commit()
    conn.close()


class TestPreviousBriefs(unittest.TestCase):
    def setUp(self) -> None:
        self.mod = load_module()

    def test_missing_db_returns_none(self) -> None:
        res = self.mod.collect_previous_briefs("/nonexistent/history.db", "2026-12-26")
        self.assertEqual(res["status"], "none")
        self.assertEqual(self.mod.format_kv(res), "previous_briefs_status: none\nprevious_briefs_count: 0")

    def test_extracts_prior_briefs_nudges_and_albums_excluding_target_date(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            db = Path(td) / "history.db"
            w_25 = json.dumps(
                [
                    {
                        "kind": "day_plan",
                        "data": {
                            "replyNudges": [
                                {
                                    "channel": "whatsapp",
                                    "sender": "Liisa",
                                    "kind": "unanswered",
                                    "age": "2 days ago",
                                    "selected": True,
                                    "summary": "Complimented Josi",
                                }
                            ]
                        },
                    },
                    {
                        "kind": "album_of_the_day",
                        "data": {"artist": "SVBKVLT", "album": "Kuzureta Kiroku", "genre": "Electronic"},
                    },
                ]
            )
            w_24 = json.dumps(
                [
                    {
                        "kind": "album_of_the_day",
                        "data": {"artist": "PENPALS", "album": "PENP4LS", "genre": "Hip Hop"},
                    }
                ]
            )
            make_db(
                db,
                [
                    (2, "2026-12-26", "# Morning Brief — Saturday\n\nToday's rerun should be excluded.", "[]"),
                    (
                        2,
                        "2026-12-25",
                        "# Morning Brief — Friday\n\nMerry Christmas! [Kyiv ceasefire](https://www.theguardian.com/kyiv)\n\n::widget[album_of_the_day]",
                        w_25,
                    ),
                    (2, "2026-12-24", "# Morning Brief — Thursday\n\nWet morning in Hamburg.", w_24),
                ],
            )
            res = self.mod.collect_previous_briefs(str(db), "2026-12-26", days=5)
            self.assertEqual(res["status"], "ok")
            self.assertEqual([b["date"] for b in res["briefs"]], ["2026-12-25", "2026-12-24"])
            self.assertEqual(len(res["nudges"]), 1)
            self.assertEqual(res["nudges"][0]["sender"], "Liisa")
            self.assertEqual(len(res["albums"]), 2)
            out = self.mod.format_kv(res)
            self.assertIn("previous_briefs_status: ok", out)
            self.assertIn("SVBKVLT — Kuzureta Kiroku (Electronic)", out)
            self.assertIn("whatsapp · Liisa", out)
            self.assertIn("Kyiv ceasefire (theguardian.com)", out)
            self.assertIn("recent_shape:", out)
            self.assertIn("album=late | links=1 | radio=no", out)
            self.assertIn("open: Merry Christmas!", out)
            self.assertNotIn("::widget[", out)
            self.assertNotIn("Today's rerun should be excluded", out)


if __name__ == "__main__":
    unittest.main()
