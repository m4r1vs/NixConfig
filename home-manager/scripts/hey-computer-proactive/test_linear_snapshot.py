import datetime as dt
import importlib.util
import json
import sqlite3
import tempfile
import unittest
from pathlib import Path
from zoneinfo import ZoneInfo

SCRIPT_PATH = Path(__file__).resolve().parent / "linear-snapshot.py"
TZ = ZoneInfo("Europe/Berlin")


def load_module():
    spec = importlib.util.spec_from_file_location("linear_snapshot", SCRIPT_PATH)
    mod = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(mod)
    return mod


def make_history_db(path: Path, completed_dates: list[str]) -> None:
    conn = sqlite3.connect(path)
    conn.execute("CREATE TABLE schedules (id INTEGER PRIMARY KEY, name TEXT)")
    conn.execute(
        "CREATE TABLE turns (id INTEGER PRIMARY KEY AUTOINCREMENT, schedule_id INTEGER, created_at INTEGER, status TEXT, answer TEXT)"
    )
    conn.execute("INSERT INTO schedules (id, name) VALUES (1, 'morning-digest')")
    for d in completed_dates:
        y, m, day = map(int, d.split("-"))
        ms = int(dt.datetime(y, m, day, 7, 0, tzinfo=TZ).timestamp() * 1000)
        conn.execute(
            "INSERT INTO turns (schedule_id, created_at, status, answer) VALUES (1, ?, 'completed', '# Morning Brief')",
            (ms,),
        )
    conn.commit()
    conn.close()


class TestLinearSnapshot(unittest.TestCase):
    def setUp(self) -> None:
        self.mod = load_module()

    def test_no_baseline_reports_cleanly(self) -> None:
        today = [
            {"id": "DEV-1", "title": "Auth flow", "state": "In Progress", "priority": "High"},
        ]
        diff = self.mod.compute_diff(today, None, None, "2026-12-17")
        self.assertEqual(diff["status"], "no_baseline")
        self.assertEqual(diff["total_open"], 1)
        out = self.mod.format_kv(diff)
        self.assertIn("linear_diff_status: no_baseline", out)

    def test_diff_detects_new_moved_updated_closed_quiet_blocker_and_skips_noise(self) -> None:
        baseline = {
            "date": "2026-12-17",
            "issues": [
                {"id": "DEV-10", "title": "Cleanup job", "state": "In Progress", "priority": "High", "updated_at": "2026-12-16T10:00:00Z"},
                {"id": "DEV-11", "title": "API review", "state": "In Review", "priority": "Medium", "updated_at": "2026-12-16T11:00:00Z"},
                {"id": "DEV-12", "title": "Self-edited ticket", "state": "In Progress", "priority": "Medium", "updated_at": "2026-12-16T12:00:00Z"},
                {"id": "DEV-13", "title": "Quiet urgent blocker", "state": "In Progress", "priority": "Urgent", "updated_at": "2026-12-08T09:00:00Z"},
                {"id": "DEV-14", "title": "Reassigned away", "state": "Todo", "priority": "Low", "updated_at": "2026-12-15T09:00:00Z"},
                {"id": "DEV-15", "title": "Unchanged backlog item", "state": "Backlog", "priority": "Low", "updated_at": "2026-12-16T09:00:00Z"},
            ],
        }
        today = [
            {"id": "DEV-10", "title": "Cleanup job", "state": "Done", "priority": "High", "updated_at": "2026-12-18T05:25:00Z", "note": "Alex cleared prod logs"},
            {"id": "DEV-11", "title": "API review", "state": "In Progress", "priority": "Medium", "updated_at": "2026-12-17T16:00:00Z", "last_actor": "Sam"},
            {"id": "DEV-12", "title": "Self-edited ticket", "state": "In Progress", "priority": "Medium", "updated_at": "2026-12-17T17:00:00Z", "last_actor_is_self": True},
            {"id": "DEV-13", "title": "Quiet urgent blocker", "state": "In Progress", "priority": "Urgent", "updated_at": "2026-12-08T09:00:00Z"},
            {"id": "DEV-15", "title": "Unchanged backlog item", "state": "Backlog", "priority": "Low", "updated_at": "2026-12-16T09:00:00Z"},
            {"id": "DEV-16", "title": "Fresh assigned task", "url": "https://linear.app/example/issue/DEV-16", "state": "Todo", "priority": "High", "due": "2026-12-19"},
            {"id": "DEV-17", "title": "Unsafe link test", "url": "javascript:alert(1)", "state": "Todo", "priority": "Low"},
        ]
        norm_today = [self.mod._normalize_issue(x) for x in today]
        diff = self.mod.compute_diff(norm_today, baseline, "2026-12-17", "2026-12-18")

        self.assertEqual(diff["status"], "ok")
        self.assertEqual(diff["since"], "2026-12-17")
        self.assertEqual([x["id"] for x in diff["newly_assigned"]], ["DEV-16", "DEV-17"])
        self.assertEqual([x["id"] for x in diff["state_changed"]], ["DEV-11"])
        self.assertEqual(diff["updated_since_last"], [])  # self-edit suppressed
        closed_ids = {x["id"] for x in diff["closed_or_removed"]}
        self.assertEqual(closed_ids, {"DEV-10", "DEV-14"})
        self.assertEqual([x["id"] for x in diff["quiet_blockers"]], ["DEV-13"])
        self.assertEqual(diff["unchanged_count"], 2)  # DEV-12 + DEV-15

        kv = self.mod.format_kv(diff)
        self.assertIn("linear_diff_since: 2026-12-17", kv)
        self.assertIn("- [new] Fresh assigned task ([DEV-16](https://linear.app/example/issue/DEV-16)", kv)
        self.assertIn("- [new] Unsafe link test (DEV-17, Todo)", kv)
        self.assertNotIn("javascript:", kv)
        self.assertIn("- [moved] API review (DEV-11): In Review -> In Progress by Sam", kv)
        self.assertIn("- [quiet_blocker] Quiet urgent blocker (DEV-13", kv)

    def test_baseline_anchors_to_last_completed_brief_not_failed_run(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            snap_dir = Path(tmp) / "linear-snapshots"
            snap_dir.mkdir()
            # Dec 17 had a completed brief; Dec 18 snapshot exists from an aborted run without a completed brief
            (snap_dir / "2026-12-17.json").write_text(json.dumps({"date": "2026-12-17", "issues": []}))
            (snap_dir / "2026-12-18.json").write_text(json.dumps({"date": "2026-12-18", "issues": []}))
            db = Path(tmp) / "history.db"
            make_history_db(db, ["2026-12-17"])

            bdate, _ = self.mod._find_baseline_snapshot(str(snap_dir), "2026-12-21", str(db))
            self.assertEqual(bdate, "2026-12-17")

    def test_cli_rejects_partial_or_suspicious_empty_without_corrupting_baseline(self) -> None:
        import subprocess
        import sys

        with tempfile.TemporaryDirectory() as tmp:
            snap_dir = Path(tmp) / "linear-snapshots"
            snap_dir.mkdir()
            (snap_dir / "2026-12-17.json").write_text(
                json.dumps(
                    {
                        "date": "2026-12-17",
                        "issues": [
                            {"id": "DEV-1", "title": "A", "state": "Todo"},
                            {"id": "DEV-2", "title": "B", "state": "In Progress"},
                            {"id": "DEV-3", "title": "C", "state": "In Review"},
                        ],
                    }
                )
            )

            # 1. complete=False must exit non-zero and NOT write 2026-12-18.json
            p1 = subprocess.run(
                [sys.executable, str(SCRIPT_PATH), "diff", "--state-dir", tmp, "--date", "2026-12-18"],
                input=json.dumps({"complete": False, "error": "rate limited", "issues": []}),
                text=True,
                capture_output=True,
            )
            self.assertNotEqual(p1.returncode, 0)
            self.assertIn("linear_diff_status: partial_input", p1.stdout)
            self.assertFalse((snap_dir / "2026-12-18.json").exists())

            # 2. Suspicious drop from 3 open issues to 0 without confirm_empty must also reject (dict and bare list)
            p2 = subprocess.run(
                [sys.executable, str(SCRIPT_PATH), "diff", "--state-dir", tmp, "--date", "2026-12-18"],
                input=json.dumps({"complete": True, "expected_count": 0, "issues": []}),
                text=True,
                capture_output=True,
            )
            self.assertNotEqual(p2.returncode, 0)
            self.assertIn("unexpected drop", p2.stdout)
            self.assertFalse((snap_dir / "2026-12-18.json").exists())

            p3 = subprocess.run(
                [sys.executable, str(SCRIPT_PATH), "diff", "--state-dir", tmp, "--date", "2026-12-18"],
                input="[]",
                text=True,
                capture_output=True,
            )
            self.assertNotEqual(p3.returncode, 0)
            self.assertIn("unexpected drop", p3.stdout)
            self.assertFalse((snap_dir / "2026-12-18.json").exists())

            # 3. expected_count mismatch must reject
            p4 = subprocess.run(
                [sys.executable, str(SCRIPT_PATH), "diff", "--state-dir", tmp, "--date", "2026-12-18"],
                input=json.dumps({"complete": True, "expected_count": 2, "issues": [{"id": "DEV-1", "title": "A", "state": "Todo"}]}),
                text=True,
                capture_output=True,
            )
            self.assertNotEqual(p4.returncode, 0)
            self.assertIn("expected_count 2 != parsed 1", p4.stdout)
            self.assertFalse((snap_dir / "2026-12-18.json").exists())


if __name__ == "__main__":
    unittest.main()
