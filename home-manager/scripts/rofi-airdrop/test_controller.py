import fcntl
import importlib.util
import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock


def _load_controller():
    path = Path(__file__).with_name("controller.py")
    spec = importlib.util.spec_from_file_location("rofi_airdrop_controller", path)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


controller = _load_controller()


class ToggleReceiveTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.runtime_root = Path(self._tmp.name)
        self._env_patch = mock.patch.dict(
            os.environ, {"XDG_RUNTIME_DIR": str(self.runtime_root)}
        )
        self._env_patch.start()

    def tearDown(self) -> None:
        self._env_patch.stop()
        self._tmp.cleanup()

    def test_toggle_receive_starts_daemon_when_idle(self) -> None:
        fake_proc = mock.Mock(pid=42424)
        with (
            mock.patch.object(controller, "is_receiver_running", return_value=False) as mock_running,
            mock.patch.object(controller, "_spawn_detached_self", return_value=fake_proc) as mock_spawn,
            mock.patch.object(controller, "stop_receiver") as mock_stop,
        ):
            rc = controller.main(["toggle-receive"])

        self.assertEqual(rc, 0)
        mock_running.assert_called_once_with()
        mock_spawn.assert_called_once_with(["receive-daemon"])
        mock_stop.assert_not_called()
        pid_file = self.runtime_root / "rofi-airdrop" / "receive.pid"
        self.assertEqual(pid_file.read_text(encoding="utf-8").strip(), "42424")

    def test_toggle_receive_stops_receiver_and_radio_when_running(self) -> None:
        with (
            mock.patch.object(controller, "is_receiver_running", return_value=True) as mock_running,
            mock.patch.object(controller, "_spawn_detached_self") as mock_spawn,
            mock.patch.object(controller, "stop_receiver", return_value=True) as mock_stop,
        ):
            rc = controller.main(["toggle-receive"])

        self.assertEqual(rc, 0)
        mock_running.assert_called_once_with()
        mock_stop.assert_called_once_with(stop_radio_too=True)
        mock_spawn.assert_not_called()

    def test_toggle_receive_respects_action_lock(self) -> None:
        lock_path = controller.runtime_dir() / "action.lock"
        with open(lock_path, "w", encoding="utf-8") as held:
            fcntl.flock(held.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            try:
                with (
                    mock.patch.object(controller, "is_receiver_running") as mock_running,
                    mock.patch.object(controller, "_spawn_detached_self") as mock_spawn,
                    mock.patch.object(controller, "stop_receiver") as mock_stop,
                    mock.patch.object(controller, "notify") as mock_notify,
                ):
                    rc = controller.main(["toggle-receive"])
            finally:
                fcntl.flock(held.fileno(), fcntl.LOCK_UN)

        self.assertEqual(rc, 0)
        mock_running.assert_not_called()
        mock_spawn.assert_not_called()
        mock_stop.assert_not_called()
        mock_notify.assert_called_once()
        self.assertIn("already running", mock_notify.call_args.args[1])


class RofiAndParserTests(unittest.TestCase):
    def test_run_rofi_does_not_override_global_message_or_textbox_theme(self) -> None:
        fake_res = mock.Mock(returncode=0, stdout="Item A\n")
        with mock.patch.object(controller.subprocess, "run", return_value=fake_res) as mock_run:
            chosen = controller.run_rofi(
                ["Item A", "Item B"],
                "AirDrop",
                mesg="Receiving as worknix • Auto-accept: ON • Wi-Fi paused",
            )

        self.assertEqual(chosen, "Item A")
        cmd = mock_run.call_args.args[0]
        self.assertIn("-mesg", cmd)
        theme_str = cmd[cmd.index("-theme-str") + 1]
        self.assertNotIn("message", theme_str)
        self.assertNotIn("textbox", theme_str)

    def test_auto_accept_normalizes_apostrophes_and_case(self) -> None:
        self.assertTrue(
            controller.matches_auto_accept("Marius\u2019 NixBook", ["Marius' NixBook"])
        )
        self.assertFalse(
            controller.matches_auto_accept("Other MacBook", ["Marius' NixBook"])
        )

    def test_receive_stream_parser_parses_ask_and_url(self) -> None:
        parser = controller.ReceiveStreamParser()
        stderr = (
            '"Marius\u2019 NixBook" ("MacBookPro18,3") wants to send:\n'
            '  "notes.txt" public.plain-text 1024 bytes\n'
            "accept? [y/N] "
        )
        events = parser.feed_stderr(stderr)
        self.assertEqual(len(events), 1)
        ev = events[0]
        self.assertIsInstance(ev, controller.AskEvent)
        self.assertEqual(ev.sender, "Marius\u2019 NixBook")
        self.assertEqual(len(ev.items), 1)
        self.assertEqual(ev.items[0].name, "notes.txt")
        self.assertEqual(ev.items[0].size_bytes, 1024)

        url_events = parser.feed_stdout('"https://example.com/share"\n')
        self.assertEqual(len(url_events), 1)
        self.assertIsInstance(url_events[0], controller.ReceivedUrlEvent)
        self.assertEqual(url_events[0].url, "https://example.com/share")


if __name__ == "__main__":
    unittest.main()
