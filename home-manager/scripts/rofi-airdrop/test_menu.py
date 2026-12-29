"""The menu against fake programs, as the shell drives it. Run by shell-menu/test.sh."""

import json
import os
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).parent.parent / "shell-menu"))
import shell_menu  # noqa: E402
import testing  # noqa: E402
from test_controller import controller  # noqa: E402

# `radio up` holds awdl0 until it is told to end. What the others do is in files
OWLY = """
cd "$FAKES" || exit
case $1 in
  radio)
    sleep "$(cat slow 2>/dev/null || echo 0)"
    if [ -e broken ]; then echo 'owly: no monitor mode' >&2; exit 2; fi
    trap 'rm -f awdl0; echo off >>radio; exit 0' TERM
    echo on >>radio; : >awdl0
    while :; do sleep 0.02; done ;;
  browse) echo started >>browses; exec sh ./browse ;;
  send) [ ! -e slow-send ] || sleep 0.5; ls awdl0 >during-send 2>&1; sh ./send ;;
  receive) echo 'receiving as lab' >&2; exec sleep 30 ;;
  doctor) sh ./doctor ;;
esac
"""
SEEN = """printf '%s\\n' 'a1b2           "Studio Mac" ([fe80::1%5]:8770)' 'c3d4           "iPad" ([fe80::2%5]:8770)'"""


def setUpModule() -> None:
    testing.assert_isolated()


class MenuTests(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        for name in ("runtime", "state", "config/rofi-airdrop", "home"):
            (self.dir / name).mkdir(parents=True)
        self.write("config/rofi-airdrop/config.json", json.dumps({
            "downloadDir": str(self.dir / "home/AirDrop"), "autoAcceptFrom": ["Test Mac"], "deviceName": "lab",
        }))
        self.write("browse", SEEN)
        self.write("send", "echo delivered")
        self.write("doctor", "printf 'awdl0: up\\nchannel 6\\n'")
        bins = {
            "OWLY": OWLY,
            "NOTIFY": "",
            "IP": 'if [ -e "$FAKES/awdl0" ]; then echo "5: awdl0 inet6 fe80::9/64 scope link"; else exit 1; fi',
            "WL_PASTE": 'cat "$FAKES/clipboard" 2>/dev/null',
            # `ghostty --class=… -e yazi --chooser-file=FILE -- DIR`
            "GHOSTTY": 'for a; do case $a in --chooser-file=*) cat "$FAKES/picked" >"${a#*=}" 2>/dev/null;; esac; done; ls "$FAKES/awdl0" >"$FAKES/during-yazi" 2>&1',
            "YAZI": "",
            "MENU": 'cp "$3" "$FAKES/state.json"; exit "$(cat "$FAKES/menu-code" 2>/dev/null || { rm "$3"; echo 0; })"',
        }
        env = {f"ROFI_AIRDROP_{key}": testing.fake(self.dir, key.lower(), script) for key, script in bins.items()}
        env.update(
            FAKES=str(self.dir), HOME=str(self.dir / "home"), XDG_RUNTIME_DIR=str(self.dir / "runtime"),
            XDG_STATE_HOME=str(self.dir / "state"), XDG_CONFIG_HOME=str(self.dir / "config"),
            PYTHONPATH=str(Path(__file__).parent.parent / "shell-menu"),
        )
        # These tests are faster than anybody can read
        for patch in (mock.patch.dict(os.environ, env), mock.patch.multiple(controller, SEEN_SECONDS=0, REPEAT_SECONDS=0)):
            patch.start()
            self.addCleanup(patch.stop)
        self.addCleanup(controller.stop_receiver)

    def write(self, name: str, text: str) -> None:
        (self.dir / name).write_text(text, encoding="utf-8")

    def read(self, name: str) -> str:
        path = self.dir / name
        return path.read_text(encoding="utf-8") if path.exists() else ""

    def start(self, *args: str) -> testing.Shell:
        shell = testing.Shell()
        self.code = None

        def run() -> None:
            self.code = controller.AirdropMenu(shell.menu).run(args)

        self.thread = threading.Thread(target=run)
        self.thread.start()
        self.addCleanup(self.end, shell)
        return shell

    def end(self, shell: testing.Shell) -> None:
        if self.thread.is_alive() and not shell.closed:
            shell.escape()
        self.thread.join(10)
        self.assertFalse(self.thread.is_alive())

    def finish(self, shell: testing.Shell) -> None:
        """Until the program ends by itself."""
        shell.until(lambda s: s.closed)
        self.thread.join(10)
        self.assertFalse(self.thread.is_alive())

    def said(self):
        """Title and text of all notifications."""
        return [tuple(call[-2:]) for call in testing.calls(self.dir, "notify")]

    def sent(self):
        return [call for call in testing.calls(self.dir, "owly") if call[0] == "send"]

    def assert_wifi_is_back(self) -> None:
        self.assertEqual(self.read("radio").split(), ["on", "off"])
        self.assertTrue(controller.action_lock().take())

    # ---- The main page

    def test_opens_before_anything_was_asked(self) -> None:
        for name in ("wl_paste", "ip"):
            testing.fake(self.dir, name, "sleep 0.7; echo https://example.org/x")
        shell = self.start()
        began = time.monotonic()
        shell.page("main", busy=True)
        self.assertLess(time.monotonic() - began, 0.4)
        self.assertEqual(shell.titles(), [
            "Start receiving", "Send files", "Send URL", "Auto-accept", "Browse nearby", "Open folder", "Radio doctor",
        ])
        shell.page("main", busy=False, status="Idle")
        self.assertEqual(shell.row("Send clipboard URL")["subtitle"], "example.org/x")

    def test_auto_accept_stays(self) -> None:
        shell = self.start().page("main", busy=False)
        self.assertEqual(shell.row("Auto-accept")["subtitle"], "On · Test Mac")
        shell.pick("Auto-accept")
        shell.until(lambda s: s.row("Auto-accept")["subtitle"] == "Off · Test Mac" and s.row("Auto-accept")["icon"] == {"name": "unchecked"})
        self.assertFalse(controller.is_auto_accept_enabled())
        shell.pick("Auto-accept")
        shell.until(lambda s: s.row("Auto-accept").get("state") == ["active"])
        self.assertEqual(self.said(), [])

    def test_receiving_starts_and_stops_in_its_row(self) -> None:
        shell = self.start().page("main", busy=False)
        shell.pick("Start receiving")
        shell.until(lambda s: s.row("Start receiving").get("state") == ["busy"])
        shell.until(lambda s: s.row("Stop receiving") and s.row("Stop radio"))
        shell.page("main", status="Receiving · Wi-Fi paused")
        self.assertTrue(controller.is_receiver_running())
        shell.pick("Stop receiving")
        shell.until(lambda s: s.row("Stop receiving") and s.row("Stop receiving")["subtitle"] == "Stopping…")
        shell.until(lambda s: s.row("Start receiving") and not s.row("Stop radio"), 10)
        self.assertFalse(controller.is_receiver_running())
        self.assertEqual(self.read("radio").split(), ["on", "off"])

    def test_why_receiving_did_not_start(self) -> None:
        self.write("broken", "")
        shell = self.start().page("main", busy=False)
        shell.pick("Start receiving")
        shell.until(lambda s: s.error == "owly: no monitor mode")
        self.assertIsNotNone(shell.row("Start receiving"))

    def test_what_failed_is_said_on_other_pages(self) -> None:
        self.write("broken", "")
        self.write("slow", "0.4")
        shell = self.start().page("main", busy=False)
        shell.pick("Start receiving")
        shell.pick("Radio doctor")
        shell.page("doctor")
        shell.until(lambda s: s.error == "Receiving: owly: no monitor mode")

    def test_a_radio_that_fails_while_a_name_is_typed(self) -> None:
        self.write("broken", "")
        self.write("slow", "0.4")
        self.write("clipboard", "https://example.org/a")
        shell = self.start()
        shell.pick("Send clipboard URL")
        shell.pick("Type a name")
        shell.page("name").until(lambda s: s.error == "owly: no monitor mode")
        shell.back()
        shell.page("devices").until(lambda s: s.error == "owly: no monitor mode")

    def test_our_radio_can_be_stopped(self) -> None:
        controller.ensure_radio_up(quiet=True)
        shell = self.start().page("main", status="Radio active")
        shell.pick("Stop radio")
        shell.until(lambda s: s.note.startswith("Stopped AWDL radio") and not s.row("Stop radio"), 10)
        self.assertEqual(self.said(), [])

    def test_the_radio_of_somebody_else_is_not_ours_to_stop(self) -> None:
        self.write("awdl0", "")
        shell = self.start().page("main", status="Radio active")
        self.assertEqual(shell.row("Stop radio")["state"], ["disabled"])
        self.assertEqual(shell.row("Stop radio")["subtitle"], "Started by something else")

    def test_doctor_is_a_page(self) -> None:
        shell = self.start().page("main", busy=False)
        shell.pick("Radio doctor")
        shell.page("doctor", busy=False)
        self.assertEqual((shell.view["body"]["text"], shell.view["body"]["state"], shell.view["layout"]), ("awdl0: up\nchannel 6", "active", "text"))
        shell.back()
        shell.page("main")
        self.write("doctor", "echo 'no radio' >&2; exit 1")
        shell.pick("Radio doctor")
        shell.page("doctor", busy=False)
        self.assertEqual((shell.view["body"]["text"], shell.view["body"]["state"]), ("no radio", "urgent"))

    def test_folder(self) -> None:
        shell = self.start().page("main")
        shell.pick("Open folder")
        self.finish(shell)
        self.assertTrue((self.dir / "home/AirDrop").is_dir())
        end = time.monotonic() + 3
        while not testing.calls(self.dir, "ghostty") and time.monotonic() < end:
            time.sleep(0.02)
        self.assertEqual(testing.calls(self.dir, "ghostty")[0][-2:], ["--", str(self.dir / "home/AirDrop")])

    def test_another_operation(self) -> None:
        lock = controller.action_lock()
        self.assertTrue(lock.take())
        shell = self.start().page("main", busy=False)
        for title in ("Start receiving", "Send files", "Browse nearby"):
            shell.pick(title)
            shell.until(lambda s: s.error == controller.BUSY)
        shell.pick("Send URL")
        shell.page("url").type("example.org")
        shell.until(lambda s: s.error == controller.BUSY)
        self.assertEqual(self.read("radio"), "")
        lock.free()
        shell.type("example.org")
        shell.page("devices")

    # ---- Sending

    def test_url_from_the_clipboard(self) -> None:
        self.write("clipboard", "https://example.org/a\n")
        shell = self.start()
        shell.pick("Send clipboard URL")
        shell.page("devices", hint="https://example.org/a", busy=True)
        shell.page("devices", busy=False, status="", columns=3)
        self.assertEqual(shell.titles(), ["Test Mac", "Studio Mac", "iPad", "Scan again", "Type a name"])
        shell.pick("iPad")
        self.finish(shell)
        self.assertEqual(self.sent(), [["send", "--name=lab", "--to=iPad", "--url=https://example.org/a"]])
        self.assertIn("awdl0", self.read("during-send"))
        self.assertEqual(self.said(), [
            ("AirDrop Sending", "Sending https://example.org/a to iPad..."),
            ("AirDrop Delivered", "Sent https://example.org/a to iPad"),
            ("AirDrop Radio", "Stopped AWDL radio — Wi-Fi reconnecting..."),
        ])
        self.assert_wifi_is_back()

    def test_typed_url(self) -> None:
        shell = self.start()
        shell.pick("Send URL")
        shell.page("url", placeholder="https://…", text="Type a link").type("foo")
        shell.until(lambda s: s.error == "Not a web address: foo")
        self.assertEqual(self.read("radio"), "")
        shell.type("example.org/b")
        shell.page("devices", hint="https://example.org/b")

    def test_devices_come_one_by_one(self) -> None:
        self.write("browse", f"{SEEN} | head -1; sleep 0.6; {SEEN} | tail -1")
        self.write("clipboard", "https://example.org/a")
        shell = self.start()
        shell.pick("Send clipboard URL")
        shell.page("devices", status="Starting the radio, Wi-Fi pauses…")
        self.assertEqual(shell.titles(), ["Test Mac", "Scan again", "Type a name"])
        shell.page("devices", status="Looking for devices…")
        shell.until(lambda s: s.row("Studio Mac"))
        self.assertTrue(shell.view["busy"])
        self.assertIsNone(shell.row("iPad"))
        self.assertEqual(shell.row("Scan again")["state"], ["urgent", "busy"])
        shell.until(lambda s: s.row("iPad"))

    def test_nobody_answered_and_scan_again(self) -> None:
        self.write("browse", "")
        self.write("clipboard", "https://example.org/a")
        shell = self.start()
        shell.pick("Send clipboard URL")
        shell.page("devices", status="Nobody answered")
        self.write("browse", SEEN)
        shell.pick("Scan again")
        shell.until(lambda s: s.view.get("select") == "primary")
        shell.until(lambda s: s.row("iPad"))
        shell.page("devices", status="", busy=False)
        self.assertEqual(self.read("radio").split(), ["on"])
        self.assertEqual(len(self.read("browses").split()), 2)

    def test_a_scan_that_failed_says_why(self) -> None:
        self.write("browse", "echo 'owly: awdl0 is gone' >&2; exit 2")
        self.write("clipboard", "https://example.org/a")
        shell = self.start()
        shell.pick("Send clipboard URL")
        shell.until(lambda s: s.error == "owly: awdl0 is gone")
        self.assertEqual((shell.view.get("status"), shell.view["busy"]), (None, False))
        shell.type("Somebody")
        self.finish(shell)
        self.assertEqual(self.sent()[0][2], "--to=Somebody")

    def test_a_radio_that_does_not_start(self) -> None:
        self.write("broken", "")
        self.write("clipboard", "https://example.org/a")
        shell = self.start()
        shell.pick("Send clipboard URL")
        shell.until(lambda s: s.error == "owly: no monitor mode")
        self.assertEqual(shell.titles(), ["Scan again"])
        self.assertNotIn("other", shell.view)
        (self.dir / "broken").unlink()
        shell.pick("Scan again")
        shell.until(lambda s: s.row("iPad"))

    def test_ours_can_be_chosen_while_the_radio_starts(self) -> None:
        self.write("slow", "0.5")
        self.write("clipboard", "https://example.org/a")
        shell = self.start()
        shell.pick("Send clipboard URL")
        shell.pick("Test Mac")
        self.finish(shell)
        self.assertEqual(self.sent()[0][2], "--to=Test Mac")
        self.assertEqual(self.read("browses"), "")
        self.assert_wifi_is_back()

    def test_enter_twice_or_held_does_not_send(self) -> None:
        self.write("clipboard", "https://example.org/a")
        with mock.patch.multiple(controller, SEEN_SECONDS=0.5, REPEAT_SECONDS=0.25):
            shell = self.start()
            shell.pick("Send clipboard URL")
            shell.page("devices")
            # Held from before the page was there until after it could be read
            until = time.monotonic() + 0.8
            while time.monotonic() < until:
                shell.pick("Test Mac")
                time.sleep(0.04)
            time.sleep(0.3)
            self.assertEqual((shell.closed, self.sent()), (False, []))
            shell.pick("Test Mac")
            self.finish(shell)
        self.assertEqual(self.sent()[0][2], "--to=Test Mac")

    def test_a_device_that_was_searched_for_is_meant(self) -> None:
        self.write("clipboard", "https://example.org/a")
        with mock.patch.object(controller, "SEEN_SECONDS", 60):
            shell = self.start()
            shell.pick("Send clipboard URL")
            shell.page("devices").send("pick", view=shell.view["id"], id="primary", action="open", query="mac")
            self.finish(shell)
        self.assertEqual(self.sent()[0][2], "--to=Test Mac")

    def test_ours_is_chosen_but_the_radio_fails(self) -> None:
        self.write("slow", "0.4")
        self.write("broken", "")
        self.write("clipboard", "https://example.org/a")
        shell = self.start()
        shell.pick("Send clipboard URL")
        shell.pick("Test Mac")
        self.finish(shell)
        self.assertEqual(self.said(), [("AirDrop Error", "owly: no monitor mode")])
        self.assertEqual(self.sent(), [])

    def test_a_typed_name(self) -> None:
        self.write("clipboard", "https://example.org/a")
        shell = self.start()
        shell.pick("Send clipboard URL")
        shell.until(lambda s: s.row("iPad"))
        # Part of the name of another one
        shell.type("Pad")
        self.finish(shell)
        self.assertEqual(self.sent()[0][2], "--to=Pad")

    def test_a_name_on_its_own_page_and_back(self) -> None:
        self.write("browse", f"sleep 0.4; {SEEN}")
        self.write("clipboard", "https://example.org/a")
        shell = self.start()
        shell.pick("Send clipboard URL")
        shell.pick("Type a name")
        shell.page("name", placeholder="Device Name…", text="Type a name").back()
        shell.page("devices")
        # Found while the other page was there, or now
        shell.until(lambda s: s.row("iPad"))
        shell.pick("Type a name")
        shell.page("name").type(" ")
        shell.type(" --help ")
        self.finish(shell)
        self.assertEqual(self.sent()[0][2], "--to=--help")

    def test_escape_ends_the_scan_and_the_radio(self) -> None:
        self.write("browse", "echo $$ >browse.pid; exec sleep 20")
        self.write("clipboard", "https://example.org/a")
        shell = self.start()
        shell.pick("Send clipboard URL")
        shell.page("devices", status="Looking for devices…")
        while not self.read("browse.pid"):
            time.sleep(0.02)
        shell.escape()
        self.thread.join(5)
        self.assertFalse(self.thread.is_alive())
        self.assertRaises(ProcessLookupError, os.kill, int(self.read("browse.pid")), 0)
        self.assertEqual(self.said(), [("AirDrop Radio", "Stopped AWDL radio — Wi-Fi reconnecting...")])
        self.assert_wifi_is_back()

    def test_escape_while_the_radio_starts(self) -> None:
        self.write("slow", "1")
        self.write("clipboard", "https://example.org/a")
        shell = self.start()
        shell.pick("Send clipboard URL")
        shell.page("devices", status="Starting the radio, Wi-Fi pauses…")
        shell.escape()
        self.thread.join(5)
        self.assertFalse(self.thread.is_alive())
        self.assertIsNone(controller.get_awdl_link_local())
        self.assertIsNone(controller._read_live_pid("radio", "owly"))
        self.assertTrue(controller.action_lock().take())

    def test_back_turns_the_radio_off_and_the_next_one_waits_for_it(self) -> None:
        self.write("clipboard", "https://example.org/a")
        shell = self.start()
        shell.pick("Send clipboard URL")
        shell.page("devices", busy=False)
        first = shell.view["id"]
        shell.back()
        shell.page("main")
        shell.pick("Browse nearby")
        shell.page("devices", busy=False, status="Pick files next")
        self.assertNotEqual(shell.view["id"], first)
        self.assertEqual(self.read("radio").split(), ["on", "off", "on"])
        self.assertEqual(shell.error, "")

    def test_a_radio_that_was_on_stays_on(self) -> None:
        self.write("awdl0", "")
        self.write("clipboard", "https://example.org/a")
        shell = self.start()
        shell.pick("Send clipboard URL")
        shell.pick("iPad")
        self.finish(shell)
        self.assertEqual(self.read("radio"), "")
        self.assertTrue((self.dir / "awdl0").exists())

    def test_the_radio_stays_on_for_a_receiver(self) -> None:
        self.write("clipboard", "https://example.org/a")
        shell = self.start()
        shell.pick("Send clipboard URL")
        shell.until(lambda s: s.row("iPad"))
        with mock.patch.object(controller, "is_receiver_running", return_value=True):
            shell.escape()
            self.thread.join(5)
        self.assertEqual(self.read("radio").split(), ["on"])
        controller.stop_radio(silent=True)

    # ---- Files

    def test_files_go_through_yazi_to_a_new_window(self) -> None:
        (self.dir / "home/a b.txt").touch()
        self.write("picked", f"{self.dir}/home/a b.txt\n{self.dir}/home/gone\n{self.dir}/home\n")
        shell = self.start()
        shell.pick("Send files")
        self.finish(shell)
        self.assertEqual(testing.calls(self.dir, "ghostty")[0][-2:], ["--", str(self.dir / "home")])
        call = testing.calls(self.dir, "menu")[0]
        self.assertEqual(call[:2], ["airdrop", "resume"])
        self.assertEqual(json.loads(self.read("state.json")), {"files": [f"{self.dir}/home/a b.txt", f"{self.dir}/home"]})
        self.assertFalse(Path(call[2]).exists())
        self.assertEqual(self.read("radio"), "")

        state = shell_menu.hand_over(controller.runtime_dir(), {"files": [f"{self.dir}/home/a b.txt"]})
        shell = self.start("resume", str(state))
        shell.page("devices", hint="a b.txt")
        self.assertFalse(state.exists())
        shell.pick("Studio Mac")
        self.finish(shell)
        self.assertEqual(self.sent(), [["send", "--name=lab", "--to=Studio Mac", "--", f"{self.dir}/home/a b.txt"]])
        self.assert_wifi_is_back()

    def test_nothing_picked_ends_without_a_word(self) -> None:
        shell = self.start("send-files")
        self.finish(shell)
        self.assertEqual((self.code, testing.calls(self.dir, "menu"), self.said(), self.read("radio")), (0, [], [], ""))

    def test_a_window_that_does_not_open_again(self) -> None:
        self.write("picked", f"{self.dir}/home\n")
        self.write("menu-code", "2")
        shell = self.start("send-files")
        self.finish(shell)
        self.assertEqual(self.code, 2)
        self.assertFalse(Path(testing.calls(self.dir, "menu")[0][2]).exists())

    def test_a_file_that_is_gone_opens_the_main_page(self) -> None:
        self.start("resume", "/nowhere/resume-x.json").page("main")

    def test_browse_then_files(self) -> None:
        self.write("picked", f"{self.dir}/home\n")
        self.write("slow-send", "")
        shell = self.start("browse")
        self.assertEqual(shell.page("devices").titles(), [])
        shell.page("devices", status="Pick files next")
        self.assertEqual(shell.titles(), ["Studio Mac", "iPad", "Scan again"])
        self.assertNotIn("other", shell.view)
        shell.pick("iPad")
        self.finish(shell)
        self.assertIn("awdl0", self.read("during-yazi"))
        self.assertEqual(self.sent(), [["send", "--name=lab", "--to=iPad", "--", f"{self.dir}/home"]])
        self.assertEqual(len(self.read("browses").split()), 1)
        self.assert_wifi_is_back()

    def test_browse_finds_nobody(self) -> None:
        self.write("browse", "")
        shell = self.start("browse")
        shell.page("devices", text="No nearby AirDrop receivers found.", busy=False)
        self.assertEqual(shell.titles(), ["Scan again"])


if __name__ == "__main__":
    unittest.main()
