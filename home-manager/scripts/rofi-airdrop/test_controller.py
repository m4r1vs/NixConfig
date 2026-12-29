import fcntl
import importlib.util
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).parent.parent / "shell-menu"))
import shell_menu  # noqa: E402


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


class PageAndParserTests(unittest.TestCase):
    CFG = controller.AirdropConfig(Path("/tmp"), "~", ["Test Mac"], "lab")

    def page(self, devices=(), **fields):
        with mock.patch.object(controller, "load_config", return_value=self.CFG):
            menu = controller.AirdropMenu(mock.Mock())
        menu.radio = mock.Mock(up=True, failed="")
        menu.devices = [controller.DiscoveredDevice(instance, name, "fe80::1") for instance, name in devices]
        menu.urls = ["https://example.org"]
        for name, value in fields.items():
            setattr(menu, name, value)
        return menu

    def test_rows_are_plain_text_on_one_line(self) -> None:
        found = self.page([("x\ny", "a\0b\x1finfo\nc"), ("z", "a b info c\u2028")], browsing=True).device_rows()[0]
        self.assertEqual(found["title"], "a b info c")

    def test_device_rows_show_the_instance_only_for_the_same_name(self) -> None:
        rows = self.page([("a1", "Mac"), ("b2", "Mac"), ("c3", "iPad")]).device_rows()
        self.assertEqual([r.get("subtitle") for r in rows], ["Direct", "a1", "b2", None, None, None])

    def test_ours_comes_first_and_only_once(self) -> None:
        titles = [r["title"] for r in self.page([("a1", "iPad"), ("b2", "TEST MAC")]).device_rows()]
        self.assertEqual(titles, ["TEST MAC", "iPad", "Scan again", "Type a name"])
        titles = [r["title"] for r in self.page([("a1", "iPad"), ("b2", "Test Mac")], browsing=True).device_rows()]
        self.assertEqual(titles, ["iPad", "Test Mac", "Scan again"])

    def send(self, answer, devices=(), page="devices"):
        """What `send_to` gets for an answer of the page."""
        menu = self.page(devices)
        with mock.patch.object(controller, "send_to", return_value=0) as sent:
            code = menu.on_name(answer) if page == "name" else menu.on_devices(answer)
        self.assertEqual(menu.radio.release.called, code is not None)
        return sent.call_args.args[1:] if sent.called else None

    def test_target_menu(self) -> None:
        pad = [("c3", "iPad")]
        self.assertEqual(self.send(shell_menu.Answer("pick", "device:c3", "open"), pad), ("iPad", "iPad"))
        self.assertEqual(self.send(shell_menu.Answer("pick", "primary", "open"), pad), ("Test Mac", "Test Mac"))
        self.assertIsNone(self.send(shell_menu.Answer("pick", "scan", "open"), pad))
        self.assertIsNone(self.send(shell_menu.Answer("pick", "type", "open"), pad))
        self.assertEqual(self.send(shell_menu.Answer("pick", "", "name", " Typed Mac "), pad, "name"), ("Typed Mac", "Typed Mac"))
        self.assertEqual(self.send(shell_menu.Answer("pick", "", "name", "Other"), pad), ("Other", "Other"))
        self.assertIsNone(self.send(shell_menu.Answer("pick", "", "name", " "), page="name"))

    def test_two_of_the_same_name_are_told_apart(self) -> None:
        self.assertEqual(self.send(shell_menu.Answer("pick", "device:b2", "open"), [("a1", "Mac"), ("b2", "Mac")]), ("b2", "Mac"))

    def commands(self, *args, **kwargs):
        with (
            mock.patch.object(controller, "notify") as notify,
            mock.patch.object(controller.subprocess, "run", return_value=mock.Mock(**kwargs.pop("result", {"returncode": 0, "stdout": "", "stderr": ""}))) as run,
        ):
            code = controller.send_to(self.CFG, *args, **kwargs)
        return run.call_args.args[0][1:], [call.args for call in notify.call_args_list][1:], code

    def test_names_are_no_options(self) -> None:
        cmd, _told, _code = self.commands("--mac", "--mac", files=[Path("/a b"), Path("/-c")])
        self.assertEqual(cmd, ["send", "--name=lab", "--to=--mac", "--", "/a b", "/-c"])
        cmd, _told, _code = self.commands("iPad", "iPad", urls=["https://example.org"])
        self.assertEqual(cmd, ["send", "--name=lab", "--to=iPad", "--url=https://example.org"])

    def test_what_the_transfer_ended_with(self) -> None:
        for result, title, body in [
            ((0, "delivered\n", ""), "AirDrop Delivered", "Sent a.txt to iPad"),
            ((1, "declined\n", ""), "AirDrop Declined", "iPad declined a.txt"),
            ((2, "failed: no space left\n", "looking for it\n1 / 2 bytes\n"), "AirDrop Send Failed", "no space left"),
            ((2, "", "looking\n\r1 / 9 bytes\r5 / 9 bytes\nowly: gone\n"), "AirDrop Send Failed", "looking\nowly: gone"),
            ((1, "", "owly: something else\n"), "AirDrop Send Failed", "owly: something else"),
            ((3, "", ""), "AirDrop Send Failed", "exit status 3"),
        ]:
            _cmd, told, code = self.commands("iPad", "iPad", files=[Path("/x/a.txt")], result=dict(zip(("returncode", "stdout", "stderr"), result)))
            self.assertEqual((told, code), ([(title, body)], result[0]))

    def test_what_opens_the_menu(self) -> None:
        for args, wanted in [([], []), (["browse"], ["browse"]), (["send-files"], ["send-files"])]:
            with mock.patch.dict(os.environ, {"ROFI_AIRDROP_MENU": "/menu"}), mock.patch.object(controller.os, "execvp", side_effect=SystemExit) as run:
                self.assertRaises(SystemExit, controller.main, args)
            run.assert_called_once_with("/menu", ["/menu", "airdrop", *wanted])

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
