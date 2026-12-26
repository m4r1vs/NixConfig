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
    ROWS = [
        controller.Row("apple", "Studio Mac", "a1b2"),
        controller.Row("refresh", "Scan again", urgent=True),
    ]

    def menu(self, stdout: str, returncode: int = 0):
        res = mock.Mock(returncode=returncode, stdout=stdout)
        with mock.patch.object(controller.subprocess, "run", return_value=res) as mock_run:
            return controller.run_menu("airdrop-target", self.ROWS, "notes.txt"), mock_run

    def test_run_rofi_opens_a_view_and_leaves_the_look_to_it(self) -> None:
        _chosen, mock_run = self.menu("0 Studio Mac\n")
        cmd = mock_run.call_args.args[0]
        self.assertEqual(cmd[1:3], ["airdrop-target", "-dmenu"])
        self.assertEqual(cmd[cmd.index("-p") + 1], "notes.txt")
        self.assertNotIn("-theme-str", cmd)
        self.assertNotIn("-mesg", cmd)

    def test_run_menu_reads_rows_by_index(self) -> None:
        self.assertEqual(self.menu("1 Studio Mac\n")[0], (1, "Studio Mac"))
        self.assertEqual(self.menu("-1 1 iPad\n")[0], (None, "1 iPad"))
        self.assertEqual(self.menu("", returncode=1)[0], (None, ""))

    def test_rows_are_plain_text_on_one_line(self) -> None:
        with mock.patch.dict(os.environ, {"ROFI_AIRDROP_ICONS": '{"apple": "A"}'}):
            line = controller.Row("apple", "a\0b\x1finfo\nc", "x\ny", active=True).line()
        self.assertEqual(line, "a b info c\0glyph\x1fA\x1fhint\x1fx y\x1factive\x1ftrue")

    def test_device_rows_show_the_instance_only_for_the_same_name(self) -> None:
        devices = [
            controller.DiscoveredDevice(instance=i, name=n, addr="fe80::1")
            for i, n in (("a1", "Mac"), ("b2", "Mac"), ("c3", "iPad"))
        ]
        self.assertEqual([r.hint for r in controller.device_rows(devices)], ["a1", "b2", ""])

    def send(self, answers, devices=()):
        """The command that sends, or None, with these answers of run_menu."""
        cfg = controller.AirdropConfig(Path("/tmp"), "~", ["Test Mac"], "lab")
        with (
            mock.patch.object(controller, "ensure_radio_up", return_value=(False, "")),
            mock.patch.object(controller, "browse_devices", return_value=list(devices)) as browse,
            mock.patch.object(controller, "notify"),
            mock.patch.object(controller, "run_menu", side_effect=answers),
            mock.patch.object(controller, "run_rofi", return_value="Typed Mac"),
            mock.patch.object(controller.subprocess, "run", return_value=mock.Mock(returncode=0, stdout="", stderr="")) as run,
        ):
            controller.choose_target_and_send(cfg, urls=["https://example.org"])
        sent = [c.args[0] for c in run.call_args_list if "send" in c.args[0]]
        return (sent[0][sent[0].index("--to") + 1] if sent else None), browse.call_count

    def test_target_menu(self) -> None:
        pad = controller.DiscoveredDevice("c3", "iPad", "fe80::1")
        self.assertEqual(self.send([(0, "")], [pad]), ("iPad", 1))
        self.assertEqual(self.send([(1, "")], [pad]), ("Test Mac", 1))
        self.assertEqual(self.send([(2, ""), (0, "")], [pad]), ("iPad", 2))
        self.assertEqual(self.send([(3, "")], [pad]), ("Typed Mac", 1))
        self.assertEqual(self.send([(None, "Other")], [pad]), ("Other", 1))
        self.assertEqual(self.send([(None, "")]), (None, 1))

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
