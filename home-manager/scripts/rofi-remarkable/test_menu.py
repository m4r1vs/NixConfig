"""The menu against fake programs, as the shell drives it. Run by shell-menu/test.sh."""

import datetime
import json
import os
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from typing import Optional
from unittest import mock

sys.path[:0] = [str(Path(__file__).parent.parent / name) for name in ("shell-menu", "remarkable-ctl")]
import ctl  # noqa: E402
import shell_menu  # noqa: E402
import testing  # noqa: E402
from test_controller import controller  # noqa: E402

# Each command answers with the file of its name, after `slow` seconds, and fails if the answer says so.
# `both` is there if something else wanted the cloud while it still made the list
CTL = """
cd "$FAKES" || exit
case $1 in
  find) echo $$ >find.pid ;;
  put | send-* | get) if kill -0 "$(cat find.pid 2>/dev/null)" 2>/dev/null; then : >both; fi ;;
esac
if [ -f "script-$1" ]; then exec sh "./script-$1" "$@"; fi
sleep "$(cat "slow-$1" 2>/dev/null || echo 0)"
cat "ctl-$1" 2>/dev/null || echo '{"ok": true}'
! grep -q '"ok": false' "ctl-$1" 2>/dev/null
"""
OFFLINE = {"ok": False, "error": "No route to the cloud", "hint": "Check the network"}
FOUND = {"ok": True, "found": True, "url": "https://www.example.org/slow", "title": "On Slowness", "browser": "zen", "browser_name": "Zen"}


def document(path: str, day: int, starred: bool = False) -> dict:
    return {"type": "file", "path": path, "name": path.rpartition("/")[2], "starred": starred, "modified_client": f"2026-01-{day:02}T00:00:00Z"}


ENTRIES = [
    {"type": "dir", "path": "/Books", "name": "Books"},
    {"type": "dir", "path": "/Reading/A & B", "name": "A & B"},
    document("/Books/Old", 1),
    document("/Books/New", 9, starred=True),
    document("/Loose", 5),
]


def setUpModule() -> None:
    testing.assert_isolated()


class MenuTests(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        for name in ("runtime", "config/remarkable", "home/D"):
            (self.dir / name).mkdir(parents=True)
        self.write("config/remarkable/config.json", json.dumps({"downloadDir": str(self.dir / "home/D")}))
        self.write("rmapi.conf", "devicetoken: made-up\n")
        self.answer("browser-tab", {"ok": True, "found": False})
        self.answer("find", {"ok": True, "entries": ENTRIES})
        bins = {
            "CTL": CTL,
            "NOTIFY": 'for a; do [ "$a" != --wait ] || cat "$FAKES/click" 2>/dev/null; done; ! [ -e "$FAKES/hold" ] || sleep 1',
            "GHOSTTY": 'for a; do case $a in --chooser-file=*) cat "$FAKES/picked" >"${a#*=}" 2>/dev/null;; esac; done',
            "YAZI": "",
            "OPEN": "",
            "CLIPBOARD_PASTE": 'cat "$FAKES/clipboard"',
            "MENU": 'cp "$3" "$FAKES/state.json"; rm "$3"',
        }
        env = {f"ROFI_REMARKABLE_{key}": testing.fake(self.dir, key.lower(), script) for key, script in bins.items()}
        env.update(
            FAKES=str(self.dir), HOME=str(self.dir / "home"), XDG_RUNTIME_DIR=str(self.dir / "runtime"),
            XDG_CONFIG_HOME=str(self.dir / "config"), RMAPI_CONFIG=str(self.dir / "rmapi.conf"),
        )
        for patch in (
            mock.patch.dict(os.environ, env),
            mock.patch.object(shell_menu.Sending, "SHOWN", 0.05),
        ):
            patch.start()
            self.addCleanup(patch.stop)

    def write(self, name: str, text: str) -> None:
        (self.dir / name).write_text(text, encoding="utf-8")

    def answer(self, command: str, value: dict) -> None:
        self.write(f"ctl-{command}", json.dumps(value))

    def cached(self, age: float = 0.0) -> None:
        controller.save_cloud_cache(ENTRIES, updated_at=time.time() - age)

    def start(self, *args: str) -> testing.Shell:
        shell = testing.Shell()
        self.code = None

        def run() -> None:
            self.code = controller.RemarkableMenu(shell.menu, controller.load_config()).run(args)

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

    def asked(self, command: str):
        return [call for call in testing.calls(self.dir, "ctl") if call[0] == command]

    def says(self, title: str):
        """The notification with this title, which comes after the window is gone."""
        end = time.monotonic() + 5
        while time.monotonic() < end:
            for call in testing.calls(self.dir, "notify"):
                if title in call:
                    return call[call.index(title):]
            time.sleep(0.02)
        self.fail(f"no {title}: {self.said()}")

    def wait_for(self, name: str) -> None:
        end = time.monotonic() + 5
        while not (self.dir / name).exists():
            self.assertLess(time.monotonic(), end)
            time.sleep(0.02)

    def leave(self, shell: testing.Shell) -> None:
        shell.escape()
        self.thread.join(5)
        self.assertFalse(self.thread.is_alive())

    # ---- The main page

    def test_opens_before_the_browser_has_answered(self) -> None:
        self.write("slow-browser-tab", "0.6")
        self.answer("browser-tab", FOUND)
        self.write("clipboard", "https://example.org/clip\n")
        shell = self.start().page("main", busy=True, status="")
        self.assertEqual(shell.titles(), [
            "Send Browser Tab", "Send URL", "Send Local File", "Browse Library", "Share Screen", "Open Downloads Folder", "Refresh Cloud Cache", "Re-pair Device",
        ])
        shell.page("main", busy=False)
        self.assertEqual(shell.row("Send Zen Tab")["subtitle"], "On Slowness")
        self.assertEqual(shell.row("Send URL")["subtitle"], "Clipboard: example.org/clip")
        self.assertIn("authenticate", shell.row("Re-pair Device")["keywords"])

    def test_sends_the_tab(self) -> None:
        self.answer("browser-tab", FOUND)
        self.answer("send-browser", {"ok": True, "title": "On Slowness", "remote_path": "/Reading/On Slowness"})
        self.cached()
        shell = self.start()
        shell.pick("Send Zen Tab")
        shell.page("sending")
        shell.until(lambda s: s.view.get("body", {}).get("detail") == "It is in /Reading")
        self.finish(shell)
        self.assertEqual(self.asked("send-browser"), [["send-browser", "--browser", "zen", "--dir", "/Reading", "--force", "--json", "--progress"]])
        self.assertEqual(self.said(), [])
        # What was sent is missing in it
        self.assertIsNone(controller.load_cloud_cache())
        self.assertEqual(controller.load_cloud_cache(allow_stale=True), ENTRIES)

    def test_a_tab_that_is_not_known_yet(self) -> None:
        self.write("slow-browser-tab", "0.4")
        self.answer("browser-tab", FOUND)
        shell = self.start()
        shell.pick("Send Browser Tab")
        shell.until(lambda s: s.row("Send Browser Tab").get("state") == ["busy"])
        self.finish(shell)
        self.assertEqual(len(self.asked("browser-tab")), 1)
        self.assertEqual(len(self.asked("send-browser")), 1)

    def test_no_tab_is_asked_again_and_then_a_url(self) -> None:
        shell = self.start().page("main", busy=False)
        self.assertEqual(shell.row("Send Browser Tab")["subtitle"], "No page is open")
        shell.pick("Send Browser Tab")
        shell.page("url", text="No page is open in the browser • The article becomes a PDF")
        self.assertEqual(len(self.asked("browser-tab")), 2)
        shell.back()
        self.answer("browser-tab", FOUND)
        shell.page("main", busy=False)
        shell.pick("Send Zen Tab")
        self.finish(shell)
        self.assertEqual(len(self.asked("send-browser")), 1)

    def test_something_else_while_the_browser_is_asked(self) -> None:
        self.write("slow-browser-tab", "0.4")
        self.answer("browser-tab", FOUND)
        self.cached()
        shell = self.start()
        shell.pick("Send Browser Tab")
        shell.pick("Browse Library")
        shell.page("library")
        time.sleep(0.6)
        self.assertEqual(self.asked("send-browser"), [])
        shell.back()
        shell.until(lambda s: s.row("Send Zen Tab"))

    def test_url_page(self) -> None:
        self.write("clipboard", "https://example.org/article")
        shell = self.start().page("main", busy=False)
        shell.pick("Send URL")
        shell.page("url", text="From the clipboard, or type another one")
        self.assertEqual(shell.titles(), ["https://example.org/article"])
        shell.type("foo")
        shell.until(lambda s: s.error == "Not a web address: foo")
        self.assertEqual(shell.titles(), [])
        shell.send("query", view="url", text="")
        shell.until(lambda s: s.titles() == ["https://example.org/article"])
        # Part of the one in the clipboard, and Enter before that row is gone
        shell.send("query", view="url", text="example.org")
        shell.send("pick", view="url", id="clipboard", action="open", query="example.org")
        self.finish(shell)
        self.assertEqual(self.asked("send-url"), [["send-url", "https://example.org", "--dir", "/Reading", "--force", "--json", "--progress"]])

    def test_url_of_the_clipboard(self) -> None:
        self.write("clipboard", "https://example.org/article")
        self.answer("send-url", OFFLINE)
        shell = self.start("send-web")
        shell.page("url", text="No page is open in the browser • From the clipboard, or type another one")
        shell.pick("https://example.org/article")
        shell.page("sending")
        shell.until(lambda s: s._complete and s.view.get("body", {}).get("state") == "urgent")
        self.assertEqual(shell.view["body"]["detail"], "No route to the cloud\nCheck the network")
        self.assertIsNotNone(shell.row("Try Again"))

    def test_not_paired(self) -> None:
        self.write("rmapi.conf", "")
        shell = self.start().page("main", status="Not paired", busy=False)
        self.assertEqual(shell.titles()[0], "Authenticate Cloud")
        self.assertNotIn("Re-pair Device", shell.titles())
        for title in ("Send Browser Tab", "Send URL", "Send Local File", "Browse Library", "Refresh Cloud Cache"):
            shell.pick(title)
            shell.page("pair")
            self.assertEqual(shell.titles(), ["Pair reMarkable Cloud"])
            shell.back()
            shell.page("main", busy=False)
        shell.pick("Browse Library")
        shell.pick("Pair reMarkable Cloud")
        self.finish(shell)
        time.sleep(0.2)
        self.assertEqual(testing.calls(self.dir, "ghostty")[0][-3:], ["-e", str(self.dir / "ctl"), "auth"])
        self.assertEqual([call[0] for call in testing.calls(self.dir, "ctl") if call[0] != "browser-tab"], [])
        self.assertEqual(self.said(), [])

    def test_screen_share(self) -> None:
        state = {"pid": os.getpid(), "transport": "usb", "status": "starting"}
        controller.stream_state_path().write_text(json.dumps(state), encoding="utf-8")
        shell = self.start().page("main", status="Screen Share: Connecting…")
        self.assertEqual(shell.titles()[0], "Stop Screen Share")
        self.assertNotIn("Share Screen", shell.titles())
        shell.back()
        self.answer("stream-stop", {"ok": False, "error": "It hangs"})
        shell.pick("Stop Screen Share")
        shell.until(lambda s: s.error == "It hangs")
        self.answer("stream-stop", {"ok": True})
        controller.stream_state_path().unlink()
        shell.pick("Stop Screen Share")
        shell.until(lambda s: s.row("Share Screen"))
        self.assertEqual(self.said(), [])
        shell.pick("Share Screen")
        self.finish(shell)
        time.sleep(0.2)
        self.assertEqual(self.asked("stream"), [["stream", "--notify"]])

    def test_screen_share_that_ends_after_the_window(self) -> None:
        state = {"pid": os.getpid(), "transport": "usb", "status": "running"}
        controller.stream_state_path().write_text(json.dumps(state), encoding="utf-8")
        self.write("slow-stream-stop", "0.4")
        for answer, title, more in (
            ({"ok": False, "error": "tablet is gone"}, "reMarkable Screen Share Error", ["tablet is gone"]),
            ({"ok": True}, "reMarkable Screen Share Stopped", []),
        ):
            self.answer("stream-stop", answer)
            shell = self.start()
            shell.pick("Stop Screen Share")
            shell.until(lambda s: s.row("Stop Screen Share").get("state") == ["busy"])
            self.leave(shell)
            self.assertEqual(self.says(title)[1:], more)

    def test_what_failed_is_said_on_other_pages(self) -> None:
        self.write("slow-find", "0.4")
        self.answer("find", OFFLINE)
        shell = self.start().page("main", busy=False)
        shell.pick("Refresh Cloud Cache")
        shell.pick("Send URL")
        shell.page("url")
        shell.until(lambda s: s.error == "reMarkable Cloud Error: No route to the cloud\nCheck the network")
        self.assertEqual(self.said(), [])

    def test_refresh_that_fails_after_the_window(self) -> None:
        self.write("slow-find", "0.4")
        self.answer("find", OFFLINE)
        shell = self.start().page("main", busy=False)
        shell.pick("Refresh Cloud Cache")
        shell.until(lambda s: s.row("Refresh Cloud Cache").get("state") == ["busy"])
        self.leave(shell)
        self.assertEqual(self.says("reMarkable Cloud Error")[1:], ["No route to the cloud\nCheck the network"])

    def test_refresh_stays(self) -> None:
        self.write("slow-find", "0.3")
        shell = self.start().page("main", busy=False)
        shell.pick("Refresh Cloud Cache")
        shell.until(lambda s: s.row("Refresh Cloud Cache").get("state") == ["busy"])
        shell.until(lambda s: s.note == "reMarkable Cloud Synced")
        shell.until(lambda s: not s.row("Refresh Cloud Cache").get("state"))
        self.assertEqual(self.said(), [])
        self.answer("find", OFFLINE)
        shell.pick("Refresh Cloud Cache")
        shell.until(lambda s: s.error == "No route to the cloud\nCheck the network")
        self.answer("find", {"ok": True, "entries": ENTRIES})
        shell.pick("Refresh Cloud Cache")
        shell.escape()
        self.thread.join(5)
        end = time.monotonic() + 3
        while not self.said() and time.monotonic() < end:
            time.sleep(0.02)
        self.assertEqual(self.said()[0][0], "reMarkable Cloud Synced")
        self.assertIn("3 documents across 2 folders", self.said()[0][1])

    def test_another_action(self) -> None:
        lock = controller.action_lock()
        self.assertTrue(lock.take())
        self.answer("browser-tab", FOUND)
        shell = self.start().page("main", busy=False)
        for title in ("Send Zen Tab", "Send Local File", "Refresh Cloud Cache"):
            shell.pick(title)
            shell.until(lambda s: s.error == controller.BUSY)
        self.assertEqual([call[0] for call in testing.calls(self.dir, "ctl")], ["browser-tab"])
        lock.free()
        shell.pick("Send Zen Tab")
        self.finish(shell)

    def test_downloads_folder(self) -> None:
        shell = self.start()
        shell.pick("Open Downloads Folder")
        self.finish(shell)
        time.sleep(0.2)
        self.assertEqual(testing.calls(self.dir, "ghostty")[0][-2:], ["--", str(self.dir / "home/D")])

    # ---- Files

    def files(self, *names: str) -> str:
        paths = [self.dir / "home" / name for name in names]
        for path in paths:
            path.touch()
        return str(shell_menu.hand_over(controller.runtime_dir(), {"files": [str(path) for path in paths], "skipped": ["x.zip"]}))

    def test_yazi_then_a_new_window(self) -> None:
        for name in ("a.PDF", "b c.md", "d.zip"):
            (self.dir / "home" / name).touch()
        self.write("picked", "".join(f"{self.dir}/home/{name}\n" for name in ("a.PDF", "b c.md", "d.zip", "D", "gone.pdf")))
        shell = self.start()
        shell.pick("Send Local File")
        self.finish(shell)
        self.assertEqual(testing.calls(self.dir, "menu")[0][:2], ["remarkable", "resume"])
        self.assertEqual(json.loads((self.dir / "state.json").read_text()), {"files": [f"{self.dir}/home/a.PDF", f"{self.dir}/home/b c.md"], "skipped": ["d.zip"]})

    def test_yazi_with_nothing_for_the_tablet(self) -> None:
        self.finish(self.start("send-files"))
        self.assertEqual((self.code, self.said()), (0, []))
        (self.dir / "home/d.zip").touch()
        self.write("picked", f"{self.dir}/home/d.zip\n")
        self.finish(self.start("send-files"))
        self.assertEqual(self.said(), [("reMarkable Upload Skipped", "Select .pdf, .epub, or .md files.\nUnsupported: d.zip")])
        self.assertEqual(testing.calls(self.dir, "menu"), [])

    def test_folders(self) -> None:
        self.write("slow-find", "0.3")
        shell = self.start("resume", self.files("a.pdf", "b.md"))
        shell.page("folders", busy=True, hint="2 files", text="Skipped: x.zip")
        self.assertEqual([(r["title"], r.get("subtitle")) for r in shell.rows], [
            ("Inbox", "/ • Default"), ("Reading", "/"), ("/", "Top level"), ("New Folder…", None),
        ])
        shell.page("folders", busy=False)
        self.assertEqual(shell.titles(), ["Inbox", "Reading", "/", "Books", "A & B", "New Folder…"])
        self.assertEqual(shell.row("A & B")["keywords"], "/Reading/A & B")
        shell.pick("A & B")
        shell.page("sending")
        shell.until(lambda s: s.view.get("body", {}).get("detail") == "They are in /Reading/A & B")
        self.finish(shell)
        self.assertEqual(self.asked("put") + self.asked("send-md"), [
            ["put", f"{self.dir}/home/a.pdf", "/Reading/A & B", "--force", "--json", "--progress"],
            ["send-md", f"{self.dir}/home/b.md", "--dir", "/Reading/A & B", "--force", "--json", "--progress"],
        ])
        self.assertEqual(self.said(), [])
        self.assertIsNone(controller.load_cloud_cache())

    def test_an_upload_does_not_wait_for_the_list(self) -> None:
        self.write("slow-find", "8")
        shell = self.start("resume", self.files("a.pdf"))
        shell.page("folders", busy=True)
        self.wait_for("find.pid")
        began = time.monotonic()
        shell.pick("Inbox")
        shell.page("sending")
        shell.until(lambda s: s.view.get("body", {}).get("detail") == "It is in /Inbox")
        self.finish(shell)
        self.assertLess(time.monotonic() - began, 3)
        self.assertEqual(shell.error, "")
        # And not both at once: they write the same files
        self.assertFalse((self.dir / "both").exists())

    def test_a_folder_that_ends_with_a_space(self) -> None:
        self.answer("find", {"ok": True, "entries": [{"type": "dir", "path": "/ Odd "}]})
        shell = self.start("resume", self.files("a.pdf"))
        shell.pick("Odd")
        self.finish(shell)
        self.assertEqual(self.asked("put")[0][2], "/ Odd /")
        # Which is the same one, also for ctl
        self.assertEqual(ctl.normalize_remote_dir("/ Odd /"), "/ Odd ")

    def test_folders_of_an_old_list_without_the_cloud(self) -> None:
        self.cached(age=5000)
        self.answer("find", OFFLINE)
        self.answer("send-md", OFFLINE)
        shell = self.start("resume", self.files("b.md"))
        shell.until(lambda s: s.error == "No route to the cloud\nCheck the network")
        self.assertEqual(shell.titles()[:5], ["Reading", "Inbox", "/", "Books", "A & B"])
        # A path that is part of another one, as it was typed
        shell.type("Reading/")
        shell.page("sending")
        shell.until(lambda s: s._complete and s.view.get("body", {}).get("state") == "urgent")
        self.assertEqual(self.asked("send-md")[0][3], "/Reading")
        self.assertEqual(shell.view["body"]["detail"], "b.md: No route to the cloud\nCheck the network")
        self.assertIsNotNone(shell.row("Try Again"))

    def test_new_folder(self) -> None:
        self.cached()
        shell = self.start("resume", self.files("a.pdf"))
        shell.pick("New Folder…")
        shell.page("folder-new", placeholder="/Reading/Articles", text="Missing parent folders are created automatically")
        shell.type(" ")
        shell.back()
        shell.pick("New Folder…")
        shell.page("folder-new").type(" /Brand/New one ")
        self.finish(shell)
        self.assertEqual(self.asked("put")[0][2], "/Brand/New one")
        self.assertEqual(self.asked("find"), [])

    def test_some_files_fail_and_try_again_retries_only_failed(self) -> None:
        self.cached()
        self.answer("put", OFFLINE)
        shell = self.start("resume", self.files("a.pdf", "b.md"))
        shell.pick("Inbox")
        shell.page("sending")
        shell.until(lambda s: s.row("Try Again"))
        self.assertEqual(shell.view["body"]["detail"], "Some files did not arrive")
        self.assertEqual((shell.row("a.pdf")["icon"], shell.row("a.pdf")["state"]), ({"name": "failed"}, ["urgent"]))
        self.assertEqual((shell.row("b.md")["icon"], shell.row("b.md")["state"]), ({"name": "chosen"}, ["active"]))

        # Try Again only retries the failed file, not the already-uploaded one
        self.answer("put", {"ok": True})
        shell.pick("Try Again")
        shell.until(lambda s: s.view.get("body", {}).get("detail") == "It is in /Inbox")
        self.finish(shell)
        self.assertEqual(len(self.asked("put")), 2)
        self.assertEqual(len(self.asked("send-md")), 1)

    # ---- The library

    def test_library(self) -> None:
        self.write("slow-find", "0.3")
        shell = self.start("browse")
        shell.page("library", busy=True, text="")
        self.assertEqual(shell.titles(), [])
        shell.page("library", busy=False)
        self.assertEqual([(r["title"], r.get("subtitle"), r.get("section"), r["icon"]) for r in shell.rows], [
            ("New", "/Books", "Starred", {"name": "pin"}),
            ("Loose", "/", "Older", {"name": "document"}),
            ("Old", "/Books", "Older", {"name": "document"}),
            ("Refresh Document List", None, "Library", {"name": "refresh"}),
        ])
        self.answer("find", {"ok": True, "entries": ENTRIES[:3]})
        shell.pick("Refresh Document List")
        shell.page("library", busy=True)
        self.assertEqual(len(shell.rows), 4)
        shell.until(lambda s: s.titles() == ["Old", "Refresh Document List"])

    def test_a_download_does_not_wait_for_the_list(self) -> None:
        self.cached(age=5000)
        self.write("slow-find", "8")
        shell = self.start("browse")
        self.wait_for("find.pid")
        shell.pick("New")
        began = time.monotonic()
        shell.pick("Download Raw Document")
        self.finish(shell)
        self.assertLess(time.monotonic() - began, 3)
        self.assertEqual(len(self.asked("get")), 1)
        self.assertFalse((self.dir / "both").exists())

    def test_library_offline(self) -> None:
        self.cached(age=5000)
        self.answer("find", OFFLINE)
        shell = self.start("browse")
        shell.until(lambda s: s.error == "No route to the cloud\nCheck the network")
        self.assertEqual(len(shell.rows), 4)
        self.assertFalse(shell.view["busy"])

    def test_library_is_empty(self) -> None:
        self.answer("find", {"ok": True, "entries": []})
        self.start("browse").page("library", text="No documents found in reMarkable Cloud.")

    def test_no_answer_in_time(self) -> None:
        with mock.patch.object(controller.subprocess, "run", side_effect=controller.subprocess.TimeoutExpired(["/a/b"], 45.0)):
            with mock.patch.dict(os.environ, {"ROFI_REMARKABLE_MENU": "x"}):
                self.assertEqual(controller.run_ctl(["find"], timeout=45.0), (1, None, "No answer after 45 seconds"))

    def test_download(self) -> None:
        self.cached()
        saved = self.dir / "home/D/New.pdf"
        saved.touch()
        self.answer("get", {"ok": True, "saved_path": str(saved), "warning": "Annotations were skipped"})
        shell = self.start("browse")
        shell.pick("New")
        shell.page("format", parent="library")
        self.assertEqual((shell.view["body"]["caption"], shell.view["body"]["text"]), ("/Books", "New"))
        shell.back()
        shell.page("library")
        shell.pick("New")
        shell.pick("Download PDF with Annotations")
        shell.page("sending")
        shell.until(lambda s: s.view.get("body", {}).get("detail") == "Annotations were skipped")
        self.finish(shell)
        self.assertEqual(self.asked("get"), [["get", "/Books/New", str(self.dir / "home/D"), "--json", "--annotations", "--progress"]])
        self.assertEqual(self.said(), [])

    def test_download_raw_shows_destination_and_releases_lock(self) -> None:
        self.cached()
        self.answer("get", {"ok": True, "saved_path": ""})
        shell = self.start("browse")
        shell.pick("Loose")
        shell.pick("Download Raw Document")
        shell.page("sending")
        shell.until(lambda s: s.view.get("body", {}).get("detail") == f"It is in {self.dir}/home/D")
        self.finish(shell)
        with controller.action_lock() as free:
            self.assertTrue(free)

    def test_download_fails(self) -> None:
        self.cached()
        self.answer("get", OFFLINE)
        shell = self.start("browse")
        shell.pick("Loose")
        shell.pick("Download Raw Document")
        shell.page("sending")
        shell.until(lambda s: s._complete and s.view.get("body", {}).get("state") == "urgent")
        self.assertEqual(shell.view["body"]["detail"], "No route to the cloud\nCheck the network")
        self.assertIsNotNone(shell.row("Try Again"))

    # ---- Transfer progress steps, multi-file progress, Esc + rejoin & Library by time

    def test_send_web_progress_step_transitions(self) -> None:
        self.write("clipboard", "https://example.org/essay")
        self.write("script-send-url", """
echo 'progress {"step": "read"}' >&2
while [ ! -e gate1 ]; do sleep 0.02; done
echo 'progress {"step": "typeset"}' >&2
while [ ! -e gate2 ]; do sleep 0.02; done
echo 'progress {"step": "upload"}' >&2
while [ ! -e gate3 ]; do sleep 0.02; done
echo '{"ok": true, "title": "On Essay", "remote_path": "/Reading/On Essay"}'
""")
        shell = self.start("send-web")
        shell.pick("https://example.org/essay")
        shell.page("sending")
        shell.until(lambda s: s.view.get("body", {}).get("detail") == "Reading the page…")
        self.assertEqual(shell.view["body"]["progress"], -1.0)
        self.assertNotIn("status", shell.view)

        self.write("gate1", "")
        shell.until(lambda s: s.view.get("body", {}).get("detail") == "Typesetting…")
        self.assertEqual(shell.view["body"]["progress"], -1.0)

        self.write("gate2", "")
        shell.until(lambda s: s._complete and s.view.get("body", {}).get("detail") == "Sending…")
        self.assertEqual(shell.view["body"]["progress"], -1.0)

        self.write("gate3", "")
        shell.until(lambda s: s.view.get("body", {}).get("detail") == "It is in /Reading")
        self.assertEqual(shell.view["body"]["text"], "On Essay")
        self.assertEqual(shell.view["body"]["progress"], 1.0)
        self.finish(shell)

    def test_multi_file_upload_one_line_per_file(self) -> None:
        self.cached()
        self.write("script-put", """
echo 'progress {"step": "upload"}' >&2
case "$2" in
  *first.pdf) while [ ! -e gate1 ]; do sleep 0.02; done ;;
  *third.epub) while [ ! -e gate3 ]; do sleep 0.02; done ;;
esac
echo '{"ok": true}'
""")
        self.write("script-send-md", """
echo 'progress {"step": "typeset"}' >&2
while [ ! -e gate2 ]; do sleep 0.02; done
echo 'progress {"step": "upload"}' >&2
echo '{"ok": true}'
""")
        shell = self.start("resume", self.files("first.pdf", "second.md", "third.epub"))
        shell.pick("Inbox")
        shell.page("sending")

        # File 1 is active with indeterminate progress on its row; files 2 and 3 are queued
        shell.until(lambda s: s._complete and s.view.get("body", {}).get("detail") == "Sending…")
        self.assertNotIn("progress", shell.view["body"])
        self.assertEqual(shell.titles(), ["first.pdf", "second.md", "third.epub", "Cancel"])
        self.assertEqual(shell.row("first.pdf")["progress"], -1.0)
        self.assertNotIn("progress", shell.row("second.md"))
        self.assertNotIn("progress", shell.row("third.epub"))

        # File 1 completes -> file 2 starts typesetting
        self.write("gate1", "")
        shell.until(lambda s: s.row("first.pdf")["icon"] == {"name": "chosen"} and s.row("second.md").get("progress") == -1.0)
        shell.until(lambda s: s.view.get("body", {}).get("detail") == "Typesetting…")
        self.assertEqual(shell.row("first.pdf")["state"], ["active"])

        # File 2 completes -> file 3 starts sending
        self.write("gate2", "")
        shell.until(lambda s: s.row("second.md")["icon"] == {"name": "chosen"} and s.row("third.epub").get("progress") == -1.0)

        # File 3 completes -> all done and window auto-closes
        self.write("gate3", "")
        shell.until(lambda s: s.view.get("body", {}).get("detail") == "They are in /Inbox")
        self.finish(shell)
        set_msgs = [m["set"] for m in shell.log if "set" in m]
        self.assertEqual([(r["title"], r["icon"], r["state"]) for r in set_msgs[-1]], [
            ("first.pdf", {"name": "chosen"}, ["active"]),
            ("second.md", {"name": "chosen"}, ["active"]),
            ("third.epub", {"name": "chosen"}, ["active"]),
        ])

    def test_escape_hides_window_notifies_and_reopen_rejoins(self) -> None:
        self.write("clipboard", "https://example.org/long")
        self.write("script-send-url", """
echo 'progress {"step": "typeset"}' >&2
while [ ! -e release ]; do sleep 0.02; done
echo '{"ok": true, "title": "Long Read", "remote_path": "/Reading/Long Read"}'
""")
        shell1 = self.start("send-web")
        shell1.pick("https://example.org/long")
        shell1.page("sending")
        shell1.until(lambda s: s.view.get("body", {}).get("detail") == "Typesetting…")

        # Hide window -> continues in notifications
        shell1.escape()
        self.assertEqual(self.says("Sending to reMarkable"), ["Sending to reMarkable", "example.org\nTypesetting…"])
        self.assertTrue(self.thread.is_alive())

        # Reopening menu rejoins live progress view, and Back shows live progress row on main
        shell2 = testing.Shell()
        thread2 = threading.Thread(target=lambda: controller.RemarkableMenu(shell2.menu, controller.load_config()).run(()))
        thread2.start()
        self.addCleanup(lambda: (not shell2.closed and shell2.escape(), thread2.join(10)))

        shell2.page("sending")
        self.assertEqual(shell2.view["body"]["detail"], "Typesetting…")
        shell2.back()
        shell2.page("main")
        row = shell2.row("To /Reading")
        self.assertIsNotNone(row)
        self.assertEqual(row["progress"], -1.0)
        shell2.pick("To /Reading")
        shell2.page("sending")

        # Closing watcher lets sender deliver final notification
        shell2.escape()
        thread2.join(5)
        self.write("release", "")
        self.thread.join(10)
        self.assertFalse(self.thread.is_alive())
        self.assertEqual(self.says("Sent to reMarkable"), ["Sent to reMarkable", "Long Read\nIt is in /Reading"])

    def test_cancel_transfer(self) -> None:
        self.cached()
        self.write("script-put", "echo $$ >put.pid; echo 'progress {\"step\": \"upload\"}' >&2; exec sleep 20")
        shell = self.start("resume", self.files("a.pdf"))
        shell.pick("Inbox")
        shell.page("sending")
        self.wait_for("put.pid")
        cancel_row = shell.until(lambda s: s.row("Cancel"))
        self.assertEqual(cancel_row["actions"][0]["confirm"], "Cancel the transfer?")
        self.assertTrue(cancel_row["actions"][0]["danger"])
        shell.pick("Cancel")
        shell.until(lambda s: s.view.get("body", {}).get("detail") == "Cancelled")
        self.assertEqual(shell.view["body"]["icon"], {"name": "cancel"})
        with controller.action_lock() as free:
            self.assertTrue(free)

    def test_library_grouped_by_time_sections(self) -> None:
        now = datetime.datetime.now(datetime.timezone.utc)

        def entry(path: str, delta: Optional[datetime.timedelta], *, starred: bool = False, page: int = 0) -> dict:
            modified = "" if delta is None else (now - delta).isoformat()
            return {
                "type": "file",
                "path": path,
                "name": path.rpartition("/")[2],
                "starred": starred,
                "modified_client": modified,
                "current_page": page,
            }

        entries = [
            entry("/Archive/Ancient", datetime.timedelta(days=400)),
            entry("/Archive/NoDate", None),
            entry("/Reading/LastMonth", datetime.timedelta(days=15), page=4),
            entry("/Reading/Yesterday", datetime.timedelta(days=1), page=2),
            entry("/Reading/JustRead", datetime.timedelta(minutes=1)),
            entry("/Books/Favorite", datetime.timedelta(days=120), starred=True, page=10),
        ]
        controller.save_cloud_cache(entries)
        shell = self.start("browse")
        shell.page("library", busy=False)

        self.assertEqual([(r["title"], r.get("section"), r.get("subtitle"), r["icon"]) for r in shell.rows], [
            ("Favorite", "Starred", "/Books · Page 11", {"name": "pin"}),
            ("JustRead", "Today", "/Reading", {"name": "document"}),
            ("Yesterday", "This week", "/Reading · Page 3", {"name": "document"}),
            ("LastMonth", "This month", "/Reading · Page 5", {"name": "document"}),
            ("Ancient", "Older", "/Archive", {"name": "document"}),
            ("NoDate", "Older", "/Archive", {"name": "document"}),
            ("Refresh Document List", "Library", None, {"name": "refresh"}),
        ])
        self.assertEqual(shell.row("JustRead")["hint"], "Just now")
        self.assertEqual(shell.row("Yesterday")["hint"], "Yesterday")
        self.assertNotIn("hint", shell.row("NoDate"))


if __name__ == "__main__":
    unittest.main()
