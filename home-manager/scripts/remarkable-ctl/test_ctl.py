import hashlib
import io
import json
import os
import subprocess
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest import mock

import ctl


class TestBrowserBridge(unittest.TestCase):
    def test_get_browser_active_tab_parses_bridge_json(self) -> None:
        bridge_payload = {
            "ok": True,
            "found": True,
            "browser": "zen",
            "browserName": "Zen",
            "url": "https://www.nytimes.com/2026/12/03/magazine/ai-chatbots-human-language.html",
            "title": "Should We Be Talking About A.I. Like It's a Person?",
            "tab": {"id": 42},
        }
        with mock.patch.object(ctl, "_run_browser_ctl", return_value=(0, bridge_payload, "")):
            tab = ctl.get_browser_active_tab()
        assert tab is not None
        self.assertTrue(tab["found"])
        self.assertTrue(tab["is_http"])
        self.assertEqual(tab["browser"], "zen")
        self.assertEqual(tab["browser_name"], "Zen")
        self.assertEqual(tab["tab_id"], 42)
        self.assertIn("nytimes.com", tab["url"])

    def test_get_browser_active_tab_returns_none_when_disconnected(self) -> None:
        with mock.patch.object(
            ctl,
            "_run_browser_ctl",
            return_value=(1, {"ok": False, "code": "NO_BRIDGE", "error": "No running browser"}, "No running browser"),
        ):
            self.assertIsNone(ctl.get_browser_active_tab())

    def test_extract_url_with_fallback_uses_browser_on_403(self) -> None:
        nyt_url = "https://www.nytimes.com/2026/12/03/magazine/ai-chatbots-human-language.html"
        browser_doc = ctl.ArticleDocument(
            title="Should We Be Talking About A.I. Like It's a Person?",
            markdown="# Should We Be Talking About A.I. Like It's a Person?\n\nFull subscriber text.",
            author="Jane Doe",
            published="2026-12-03",
            source_url=nyt_url,
            domain="nytimes.com",
            lang="en",
        )
        with mock.patch.object(
            ctl,
            "extract_url_with_defuddle",
            side_effect=ctl.RemarkableError("defuddle failed to parse: HTTP 403 Allow JS"),
        ) as mock_defuddle:
            with mock.patch.object(
                ctl,
                "extract_url_via_browser",
                return_value=browser_doc,
            ) as mock_browser:
                doc = ctl.extract_url_with_fallback(nyt_url)

        mock_defuddle.assert_called_once_with(nyt_url)
        mock_browser.assert_called_once_with(nyt_url, browser=None)
        self.assertEqual(doc.title, browser_doc.title)
        self.assertIn("Full subscriber text.", doc.markdown)

    def test_extract_url_with_fallback_respects_no_browser_and_via_browser(self) -> None:
        url = "https://www.nytimes.com/2026/12/03/magazine/ai-chatbots-human-language.html"
        with mock.patch.object(
            ctl,
            "extract_url_with_defuddle",
            side_effect=ctl.RemarkableError("HTTP 403"),
        ):
            with self.assertRaises(ctl.RemarkableError):
                ctl.extract_url_with_fallback(url, allow_browser_fallback=False)

        browser_doc = ctl.ArticleDocument(title="Direct Browser", markdown="Body", source_url=url, domain="nytimes.com")
        with mock.patch.object(ctl, "extract_url_with_defuddle") as mock_defuddle:
            with mock.patch.object(ctl, "extract_url_via_browser", return_value=browser_doc) as mock_browser:
                doc = ctl.extract_url_with_fallback(url, via_browser=True, browser="helium")
        mock_defuddle.assert_not_called()
        mock_browser.assert_called_once_with(url, browser="helium")
        self.assertEqual(doc.title, "Direct Browser")

    def test_article_from_extracted_payload_normalizes_metadata(self) -> None:
        payload = {
            "ok": True,
            "browser": "zen",
            "article": {
                "url": "https://www.nytimes.com/2026/12/03/essay.html",
                "title": "Essay Title",
                "markdown": "Paragraph one.\n\nParagraph two.",
                "author": "Author Name",
                "site": "Author Name",
                "published": "2026-12-03",
                "image": "https://static01.nyt.com/images/hero.jpg",
                "lang": "en-US",
            },
        }
        doc = ctl.article_from_extracted_payload(payload)
        self.assertEqual(doc.title, "Essay Title")
        self.assertEqual(doc.domain, "nytimes.com")
        self.assertEqual(doc.site, "")
        self.assertEqual(doc.image_url, "https://static01.nyt.com/images/hero.jpg")
        self.assertEqual(doc.lang, "en")

    def test_cmd_send_article_reads_stdin_and_uploads(self) -> None:
        raw_article = json.dumps({
            "url": "https://example.org/post",
            "title": "Live Extracted",
            "markdown": "Rendered content from browser.",
            "author": "Ada",
        })
        cfg = ctl.load_config()
        parser = ctl.build_parser()
        args = parser.parse_args(["send-article", "--stdin", "--force", "--json"])
        with mock.patch.object(ctl.sys, "stdin", io.StringIO(raw_article)):
            with mock.patch.object(ctl, "_render_and_upload_article", return_value=0) as mock_upload:
                rc = ctl.cmd_send_article(args, cfg)
        self.assertEqual(rc, 0)
        mock_upload.assert_called_once()
        uploaded_doc = mock_upload.call_args.args[0]
        self.assertEqual(uploaded_doc.title, "Live Extracted")
        self.assertEqual(uploaded_doc.markdown, "Rendered content from browser.")


class TestUrlPrompt(unittest.TestCase):
    def ask(self, env, suggested=None, returncode=0, stdout="https://example.org/a\n"):
        """The answer, the command and the rows for rofi or for the shell."""
        calls = []

        def run(cmd, **kwargs):
            calls.append((cmd, kwargs["input"]))
            return mock.Mock(returncode=returncode, stdout=stdout)

        env = {"REMARKABLE_ROFI": "rofi", "REMARKABLE_PICK": "", **env}
        with mock.patch.dict(os.environ, env), mock.patch.object(ctl.subprocess, "run", side_effect=run):
            url = ctl.prompt_url_rofi(suggested)
        return (url, *calls[0])

    def test_view(self) -> None:
        shell = {"REMARKABLE_PICK": "/bin/wayland-shell"}
        url, cmd, rows = self.ask(shell, stdout='{"text":"https://example.org/a"}\n')
        self.assertEqual(cmd, ["/bin/wayland-shell", "pick", "--json", "--other", "Send this URL", "--icon", "link", "--placeholder", "https://…"])
        self.assertEqual(url, "https://example.org/a")
        [view] = [json.loads(line)["view"] for line in rows.splitlines()]
        self.assertEqual((view["id"], view["text"]), ("pick", "No page is open in the browser • The article becomes a PDF"))
        url, _cmd, rows = self.ask(shell, "https://example.org/a", stdout='{"id":"https://example.org/a"}\n')
        view, row = map(json.loads, rows.splitlines())
        self.assertIn("From the clipboard", view["view"]["text"])
        self.assertEqual((url, row["row"]["id"]), ("https://example.org/a", "https://example.org/a"))
        self.assertEqual(self.ask(shell, stdout='{"text":" example.org/b "}\n')[0], "https://example.org/b")
        self.assertEqual(self.ask(shell, stdout='{"text":"foo"}\n')[0], "foo")
        self.assertIsNone(self.ask(shell, returncode=1, stdout="")[0])

    def test_no_window(self) -> None:
        with self.assertRaises(ctl.RemarkableError):
            self.ask({"REMARKABLE_PICK": "/bin/wayland-shell"}, returncode=2, stdout="")

    def test_without_view(self) -> None:
        url, cmd, rows = self.ask({}, "https://example.org/a")
        self.assertEqual(url, "https://example.org/a")
        self.assertIn("-theme-str", cmd)
        self.assertEqual(rows, "https://example.org/a")


class TestMarkdownAndRmapiHelpers(unittest.TestCase):
    def test_frontmatter_and_filename_sanitization(self) -> None:
        raw = '---\ntitle: "A/B: Testing & Reading"\nauthor: Ada Lovelace\ndate: 2026-12-01\n---\n\nBody text.'
        meta, body = ctl.parse_yaml_frontmatter(raw)
        self.assertEqual(meta["title"], "A/B: Testing & Reading")
        self.assertEqual(meta["author"], "Ada Lovelace")
        self.assertEqual(body, "Body text.")
        self.assertEqual(ctl.sanitize_filename(meta["title"]), "A B Testing & Reading")

    def test_normalize_rmapi_nodes_resolves_nested_paths(self) -> None:
        nodes = [
            {"id": "d1", "name": "Reading", "type": "CollectionType", "parent": ""},
            {"id": "d2", "name": "Tech", "type": "CollectionType", "parent": "d1"},
            {"id": "f1", "name": "Article", "type": "DocumentType", "parent": "d2", "starred": True, "tags": ["nix"]},
        ]
        normalized = ctl.normalize_rmapi_nodes(nodes)
        by_id = {e["id"]: e for e in normalized}
        self.assertEqual(by_id["d1"]["path"], "/Reading")
        self.assertEqual(by_id["d2"]["path"], "/Reading/Tech")
        self.assertEqual(by_id["f1"]["path"], "/Reading/Tech/Article")
        self.assertEqual(by_id["f1"]["type"], "file")
        self.assertTrue(by_id["f1"]["starred"])
        self.assertEqual(by_id["f1"]["tags"], ["nix"])

    def test_unauthenticated_status_returns_hint_and_nonzero(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            fake_cfg = Path(td) / "missing.conf"
            with mock.patch.dict(os.environ, {"RMAPI_CONFIG": str(fake_cfg)}):
                self.assertFalse(ctl.has_rmapi_credentials())
                with self.assertRaises(ctl.RemarkableError) as ctx:
                    ctl.require_auth()
                self.assertEqual(ctx.exception.code, 2)
                self.assertIn("my.remarkable.com", ctx.exception.hint)

    def test_put_rejects_markdown_with_helpful_hint(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            md = Path(td) / "note.md"
            md.write_text("# Hello\n", encoding="utf-8")
            with self.assertRaises(ctl.RemarkableError) as ctx:
                ctl.upload_local_file(md, "/Inbox")
            self.assertIn("send-md", str(ctx.exception))

    def test_prepare_markdown_images_falls_back_cleanly_and_handles_parens(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            md = (
                "Before\n\n"
                "![Architecture Diagram](https://example.invalid/diagram_(v2).png \"Title\")\n\n"
                "After"
            )
            out = ctl.prepare_markdown_images(md, Path(td), base_url="https://example.invalid", fetch_remote=False)
            self.assertIn("*[Image: Architecture Diagram]*", out)
            self.assertNotIn("https://example.invalid/diagram_(v2).png", out)

    def test_prepare_markdown_images_resolves_root_relative_web_urls_without_local_fallback(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            td_path = Path(td)
            assets_dir = td_path / "assets"
            local_secret = td_path / "secret.png"
            local_secret.write_bytes(b"\x89PNG\r\n\x1a\nfake")

            downloaded = assets_dir / "img_fetched.png"

            def fake_download(url: str, dest_dir: Path, referer: str = "") -> Path:
                dest_dir.mkdir(parents=True, exist_ok=True)
                downloaded.write_bytes(b"\x89PNG\r\n\x1a\nremote")
                return downloaded

            with mock.patch.object(ctl, "_download_image", side_effect=fake_download) as dl_mock:
                out = ctl.prepare_markdown_images(
                    "![Hero](/images/hero.png)",
                    assets_dir,
                    base_url="https://example.com/articles/2026/post.html",
                    base_dir=None,
                )
            dl_mock.assert_called_once_with(
                "https://example.com/images/hero.png",
                assets_dir,
                referer="https://example.com/articles/2026/post.html",
            )
            self.assertIn("![Hero](img_fetched.png)", out)

            # Without base_dir (`send-url` / `send-article`), absolute local paths must never be copied.
            out_no_leak = ctl.prepare_markdown_images(
                f"![Leak]({local_secret})",
                assets_dir,
                base_url="",
                base_dir=None,
            )
            self.assertIn("*[Image: Leak]*", out_no_leak)
            self.assertEqual(list(assets_dir.glob("local_*")), [])

            # With base_dir (`send-md`), local images continue to embed cleanly.
            out_local = ctl.prepare_markdown_images(
                "![Local](secret.png)",
                assets_dir,
                base_url="https://example.com/post",
                base_dir=td_path,
            )
            self.assertEqual(len(list(assets_dir.glob("local_*.png"))), 1)
            self.assertIn("![Local](local_", out_local)

    def test_typst_document_embeds_reforma_fonts_ligatures_and_cover_page(self) -> None:
        doc = ctl.ArticleDocument(
            title="Test Article",
            markdown="Hello",
            author="Ada Lovelace",
            published="2026-12-05",
            source_url="https://example.com/post",
            domain="example.com",
            image_url="https://example.com/cover.jpg",
            lang="en",
        )
        src = ctl.build_typst_document(doc, "Hello world.", cover_image_filename="img_cover.jpg")
        self.assertIn('"Reforma 1969"', src)
        self.assertIn('"Reforma 2018"', src)
        self.assertIn("discretionary-ligatures: true", src)
        self.assertIn("leading: 0.95em", src)
        self.assertIn("spacing: 2.05em", src)
        self.assertIn("keep-with-next", src)
        self.assertIn('#image("img_cover.jpg"', src)
        self.assertIn("#pagebreak()", src)
        self.assertIn("width: 157mm", src)
        self.assertIn("height: 210mm", src)
        self.assertIn("#let divider() = horizontalrule", src)


class TestScreenStream(unittest.TestCase):
    def _make_cfg(self, *, wifi_alias: str = "remarkable", wifi_host: str = "192.168.0.212") -> ctl.RemarkableConfig:
        return ctl.RemarkableConfig(
            reading_dir="/Reading",
            inbox_dir="/Inbox",
            download_dir=Path("/tmp/dl"),
            download_dir_display="~/Downloads/reMarkable",
            font_family="Reforma 1969",
            sans_font_family="Reforma 2018",
            ssh_usb_host="10.11.99.1",
            ssh_wifi_host=wifi_host,
            ssh_usb_alias="remarkable-usb",
            ssh_wifi_alias=wifi_alias,
        )

    def test_resolve_stream_target_prefers_usb_and_falls_back_to_wifi(self) -> None:
        cfg = self._make_cfg()
        with mock.patch.object(ctl, "_probe_ssh_host", side_effect=[(True, "")]) as probe:
            host, transport = ctl.resolve_stream_target(cfg)
        self.assertEqual((host, transport), ("remarkable-usb", "usb"))
        probe.assert_called_once_with("remarkable-usb", connect_timeout=2)

        with mock.patch.object(
            ctl,
            "_probe_ssh_host",
            side_effect=[(False, "Connection timed out"), (True, "")],
        ) as probe:
            host, transport = ctl.resolve_stream_target(cfg)
        self.assertEqual((host, transport), ("remarkable", "wifi"))
        self.assertEqual(probe.call_count, 2)

        with mock.patch.object(
            ctl,
            "_probe_ssh_host",
            side_effect=[(False, "No route to host"), (False, "Connection refused")],
        ):
            with self.assertRaises(ctl.RemarkableError) as ctx:
                ctl.resolve_stream_target(cfg)
        self.assertIn("No route to host", str(ctx.exception))
        self.assertIn("Connection refused", str(ctx.exception))

    def test_resolve_stream_target_explicit_host(self) -> None:
        cfg = self._make_cfg()
        with mock.patch.object(ctl, "_probe_ssh_host", return_value=(True, "")) as probe:
            host, transport = ctl.resolve_stream_target(cfg, explicit_host="remarkable-wifi")
        self.assertEqual((host, transport), ("remarkable-wifi", "wifi"))
        probe.assert_called_once_with("remarkable-wifi", connect_timeout=4)

        with mock.patch.object(ctl, "_probe_ssh_host", return_value=(True, "")):
            host, transport = ctl.resolve_stream_target(cfg, explicit_host="10.0.0.99")
        self.assertEqual((host, transport), ("10.0.0.99", "custom"))

    def test_ensure_remote_stream_binary_skips_when_sha_matches(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            local_bin = Path(td) / "gomarkablestream-RM2-lite"
            payload = b"fake-arm-binary-v1.5.0"
            local_bin.write_bytes(payload)
            expected_sha = hashlib.sha256(payload).hexdigest()

            fake_ssh = subprocess.CompletedProcess(
                args=["ssh"],
                returncode=0,
                stdout=f"{expected_sha}  /home/root/goMarkableStream\n",
                stderr="",
            )
            with mock.patch.dict(os.environ, {"REMARKABLE_STREAM_BINARY": str(local_bin)}):
                with mock.patch.object(ctl.subprocess, "run", return_value=fake_ssh) as run_mock:
                    info = ctl.ensure_remote_stream_binary("remarkable-usb")

        self.assertFalse(info["deployed"])
        self.assertEqual(info["sha256"], expected_sha)
        run_mock.assert_called_once()

    def test_ensure_remote_stream_binary_deploys_atomically_and_falls_back_to_legacy_scp(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            local_bin = Path(td) / "gomarkablestream-RM2-lite"
            payload = b"new-arm-binary-v1.5.0"
            local_bin.write_bytes(payload)
            expected_sha = hashlib.sha256(payload).hexdigest()

            calls = []

            def fake_run(cmd, **_kwargs):
                calls.append(cmd)
                if len(calls) == 1:
                    # Remote sha256sum missing
                    return subprocess.CompletedProcess(cmd, 0, stdout="", stderr="")
                if len(calls) == 2:
                    # Default SFTP scp fails on Dropbear without sftp-server
                    return subprocess.CompletedProcess(cmd, 1, stdout="", stderr="subsystem request failed on channel 0")
                if len(calls) == 3:
                    # Legacy scp -O succeeds
                    return subprocess.CompletedProcess(cmd, 0, stdout="", stderr="")
                # chmod +x && mv -f succeeds
                return subprocess.CompletedProcess(cmd, 0, stdout="", stderr="")

            with mock.patch.dict(os.environ, {"REMARKABLE_STREAM_BINARY": str(local_bin)}):
                with mock.patch.object(ctl.subprocess, "run", side_effect=fake_run):
                    info = ctl.ensure_remote_stream_binary("remarkable-usb")

        self.assertTrue(info["deployed"])
        self.assertEqual(info["sha256"], expected_sha)
        self.assertEqual(len(calls), 4)
        self.assertIn("-O", calls[2])
        self.assertIn("remarkable-usb:/home/root/goMarkableStream.new", calls[2])
        self.assertIn("chmod +x /home/root/goMarkableStream.new && mv -f /home/root/goMarkableStream.new /home/root/goMarkableStream", calls[3][-1])

    def test_start_stream_tunnel_and_viewer_build_expected_commands(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            with mock.patch.dict(
                os.environ,
                {
                    "XDG_RUNTIME_DIR": td,
                    "REMARKABLE_SSH": "/nix/store/ssh",
                    "REMARKABLE_HELIUM": "/nix/store/helium",
                },
            ):
                fake_proc = mock.MagicMock()
                fake_proc.pid = 4242
                with mock.patch.object(ctl.subprocess, "Popen", return_value=fake_proc) as popen_mock:
                    ctl.start_stream_tunnel("remarkable-usb", 41234, Path(td) / "ssh.log")
                ssh_cmd = popen_mock.call_args.args[0]
                self.assertEqual(ssh_cmd[0], "/nix/store/ssh")
                self.assertIn("ExitOnForwardFailure=yes", ssh_cmd)
                self.assertIn("ServerAliveInterval=5", ssh_cmd)
                self.assertIn("ServerAliveCountMax=3", ssh_cmd)
                self.assertIn("127.0.0.1:41234:127.0.0.1:2001", ssh_cmd)
                self.assertIn(
                    "exec env RK_HTTPS=false RK_JWT_ENABLED=false RK_SERVER_BIND_ADDR=127.0.0.1:2001 /home/root/goMarkableStream -unsafe",
                    ssh_cmd[-1],
                )

                with mock.patch.object(ctl.subprocess, "Popen", return_value=fake_proc) as viewer_popen:
                    ctl.launch_stream_viewer(41234)
                viewer_cmd = viewer_popen.call_args.args[0]
                self.assertEqual(viewer_cmd[0], "/nix/store/helium")
                self.assertIn("--app=http://127.0.0.1:41234/", viewer_cmd)
                self.assertIn(f"--user-data-dir={Path(td) / 'rofi-remarkable' / 'stream-profile'}", viewer_cmd)
                self.assertIn("--no-first-run", viewer_cmd)
                self.assertIn("--no-default-browser-check", viewer_cmd)

    def test_stream_state_detects_and_cleans_stale_pid(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            with mock.patch.dict(os.environ, {"XDG_RUNTIME_DIR": td}):
                ctl.write_stream_state({"pid": 999999999, "host": "remarkable-usb", "transport": "usb"})
                self.assertTrue(ctl.stream_state_path().is_file())
                with mock.patch.object(ctl, "_pid_is_alive", return_value=False):
                    self.assertIsNone(ctl.read_stream_state(cleanup_stale=True))
                self.assertFalse(ctl.stream_state_path().is_file())

    def test_cmd_stream_lifecycle_tears_down_ssh_and_remote_on_viewer_close(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            cfg = self._make_cfg()
            parser = ctl.build_parser()
            args = parser.parse_args(["stream", "--port", "42001", "--json"])

            fake_ssh = mock.MagicMock()
            fake_ssh.pid = 20001
            fake_ssh.poll.return_value = None

            fake_viewer = mock.MagicMock()
            fake_viewer.pid = 20002
            # Viewer exits immediately on first poll in loop
            fake_viewer.poll.side_effect = [0, 0]

            stdout_buf = io.StringIO()
            with mock.patch.dict(os.environ, {"XDG_RUNTIME_DIR": td}):
                with mock.patch.object(ctl, "resolve_stream_target", return_value=("remarkable-usb", "usb")):
                    with mock.patch.object(ctl, "ensure_remote_stream_binary", return_value={"deployed": False, "sha256": "a" * 64}):
                        with mock.patch.object(ctl, "stop_remote_stream", return_value=True) as stop_remote:
                            with mock.patch.object(ctl, "start_stream_tunnel", return_value=fake_ssh):
                                with mock.patch.object(ctl, "wait_for_stream_ready", return_value="v1.5.0"):
                                    with mock.patch.object(ctl, "launch_stream_viewer", return_value=fake_viewer):
                                        with mock.patch.object(ctl.sys, "stdout", stdout_buf):
                                            rc = ctl.cmd_stream(args, cfg)

            self.assertEqual(rc, 0)
            emitted = json.loads(stdout_buf.getvalue())
            self.assertTrue(emitted["ok"])
            self.assertFalse(emitted["already_running"])
            self.assertEqual(emitted["transport"], "usb")
            self.assertEqual(emitted["host"], "remarkable-usb")
            self.assertEqual(emitted["local_port"], 42001)
            # Called once before start (stale cleanup) and once on teardown
            self.assertEqual(stop_remote.call_count, 2)
            fake_ssh.terminate.assert_called_once()
            self.assertFalse((Path(td) / "rofi-remarkable" / "stream.json").exists())

    def test_cmd_stream_status_and_stop(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            cfg = self._make_cfg()
            parser = ctl.build_parser()
            with mock.patch.dict(os.environ, {"XDG_RUNTIME_DIR": td}):
                # Status when inactive
                buf = io.StringIO()
                with mock.patch.object(ctl.sys, "stdout", buf):
                    rc = ctl.cmd_stream_status(parser.parse_args(["stream-status", "--json"]), cfg)
                self.assertEqual(rc, 0)
                self.assertFalse(json.loads(buf.getvalue())["running"])

                # Status when active
                ctl.write_stream_state(
                    {
                        "pid": os.getpid(),
                        "ssh_pid": 1234,
                        "viewer_pid": 5678,
                        "host": "remarkable",
                        "transport": "wifi",
                        "local_port": 41234,
                        "url": "http://127.0.0.1:41234/",
                        "status": "running",
                    }
                )
                buf = io.StringIO()
                with mock.patch.object(ctl.sys, "stdout", buf):
                    rc = ctl.cmd_stream_status(parser.parse_args(["stream-status", "--json"]), cfg)
                self.assertEqual(rc, 0)
                data = json.loads(buf.getvalue())
                self.assertTrue(data["running"])
                self.assertEqual(data["transport"], "wifi")

                # Stop active stream
                buf = io.StringIO()
                with mock.patch.object(ctl, "_terminate_pid", return_value=True) as term_mock:
                    with mock.patch.object(ctl, "stop_remote_stream", return_value=True) as stop_remote:
                        with mock.patch.object(ctl.sys, "stdout", buf):
                            rc = ctl.cmd_stream_stop(parser.parse_args(["stream-stop", "--json"]), cfg)
                self.assertEqual(rc, 0)
                stopped = json.loads(buf.getvalue())
                self.assertTrue(stopped["stopped"])
                self.assertTrue(stopped["was_running"])
                self.assertGreaterEqual(term_mock.call_count, 1)
                stop_remote.assert_called_once_with("remarkable", connect_timeout=3)
                self.assertFalse(ctl.stream_state_path().exists())


class TestCmdGet(unittest.TestCase):
    def _make_zip(self, path: Path, members: dict) -> None:
        with zipfile.ZipFile(path, "w") as zf:
            for name, content in members.items():
                zf.writestr(name, content)

    def _run_get(self, cli_args, fake_rmapi):
        cfg = ctl.load_config()
        parser = ctl.build_parser()
        args = parser.parse_args(["get", *cli_args])
        buf = io.StringIO()
        with mock.patch.object(ctl, "require_auth", return_value=Path("/tmp/rmapi.conf")):
            with mock.patch.object(ctl, "run_rmapi", side_effect=fake_rmapi) as rmapi_mock:
                with mock.patch.object(ctl.sys, "stdout", buf):
                    rc = ctl.cmd_get(args, cfg)
        return rc, buf.getvalue(), rmapi_mock

    def test_get_annotations_pagecount_zero_extracts_pdf_and_removes_zip(self) -> None:
        pdf_bytes = b"%PDF-1.7\n1 0 obj\n<<>>\nendobj\n%%EOF\n"
        with tempfile.TemporaryDirectory() as td:
            out_dir = Path(td)

            def fake_rmapi(cmd_args, cwd=None, **_kwargs):
                self.assertEqual(cmd_args, ["geta", "/Reading/New Paper"])
                self._make_zip(
                    Path(cwd) / "New Paper.zip",
                    {
                        "abcd-1234.content": json.dumps({"fileType": "pdf", "pageCount": 0}),
                        "abcd-1234.pdf": pdf_bytes,
                    },
                )
                return subprocess.CompletedProcess(
                    ["rmapi", *cmd_args],
                    1,
                    stdout="",
                    stderr="PageCount is 0.\nFailed to generate annotations for New Paper with the document has no pages\n",
                )

            rc, out, rmapi_mock = self._run_get(["/Reading/New Paper", str(out_dir), "--annotations", "--json"], fake_rmapi)

            self.assertEqual(rc, 0)
            rmapi_mock.assert_called_once()
            expected_pdf = out_dir / "New Paper.pdf"
            self.assertTrue(expected_pdf.is_file())
            self.assertEqual(expected_pdf.read_bytes(), pdf_bytes)
            self.assertFalse((out_dir / "New Paper.zip").exists())

            data = json.loads(out)
            self.assertTrue(data["ok"])
            self.assertFalse(data["annotations"])
            self.assertTrue(data["annotations_skipped"])
            self.assertEqual(data["fallback"], "raw_pdf")
            self.assertIn("PageCount == 0", data["warning"])
            self.assertEqual(data["saved_path"], str(expected_pdf))
            self.assertEqual(data["files"], [str(expected_pdf)])

    def test_get_annotations_no_pages_human_output_and_rmdoc_cleanup(self) -> None:
        pdf_bytes = b"%PDF-1.7\nhello\n%%EOF\n"
        with tempfile.TemporaryDirectory() as td:
            out_dir = Path(td)

            def fake_rmapi(cmd_args, cwd=None, **_kwargs):
                self._make_zip(
                    Path(cwd) / "Unread.rmdoc",
                    {
                        "1111.content": json.dumps({"fileType": "pdf", "pageCount": 0}),
                        "1111.pdf": pdf_bytes,
                    },
                )
                # Even if an rmapi build exits 0 after printing the error without writing -annotations.pdf
                return subprocess.CompletedProcess(
                    ["rmapi", *cmd_args],
                    0,
                    stdout="the document has no pages\n",
                    stderr="",
                )

            rc, out, _ = self._run_get(["/Inbox/Unread", str(out_dir), "--annotations"], fake_rmapi)

            self.assertEqual(rc, 0)
            expected_pdf = out_dir / "Unread.pdf"
            self.assertTrue(expected_pdf.is_file())
            self.assertEqual(expected_pdf.read_bytes(), pdf_bytes)
            self.assertFalse((out_dir / "Unread.rmdoc").exists())
            self.assertIn(f"Downloaded /Inbox/Unread -> {expected_pdf}", out)
            self.assertIn("Note:", out)
            self.assertIn("PageCount == 0", out)

    def test_get_annotations_pagecount_zero_preserves_preexisting_rmdoc(self) -> None:
        pdf_bytes = b"%PDF-1.7\nfrom-zip\n%%EOF\n"
        with tempfile.TemporaryDirectory() as td:
            out_dir = Path(td)
            preexisting = out_dir / "Paper.rmdoc"
            preexisting.write_bytes(b"preexisting-rmdoc")

            def fake_rmapi(cmd_args, cwd=None, **_kwargs):
                self._make_zip(
                    Path(cwd) / "Paper.zip",
                    {"id.pdf": pdf_bytes},
                )
                return subprocess.CompletedProcess(
                    ["rmapi", *cmd_args],
                    1,
                    stdout="",
                    stderr="PageCount is 0.\n",
                )

            rc, out, _ = self._run_get(["/Reading/Paper", str(out_dir), "--annotations", "--json"], fake_rmapi)

            self.assertEqual(rc, 0)
            self.assertTrue((out_dir / "Paper.pdf").is_file())
            self.assertFalse((out_dir / "Paper.zip").exists())
            self.assertTrue(preexisting.is_file())
            self.assertEqual(preexisting.read_bytes(), b"preexisting-rmdoc")
            data = json.loads(out)
            self.assertEqual(data["saved_path"], str(out_dir / "Paper.pdf"))

    def test_get_annotations_pagecount_zero_falls_back_to_rmapi_get_if_no_zip_left(self) -> None:
        pdf_bytes = b"%PDF-1.7\nvia-get\n%%EOF\n"
        with tempfile.TemporaryDirectory() as td:
            out_dir = Path(td)
            calls = []

            def fake_rmapi(cmd_args, cwd=None, **_kwargs):
                calls.append((list(cmd_args), Path(cwd)))
                if cmd_args[0] == "geta":
                    return subprocess.CompletedProcess(
                        ["rmapi", *cmd_args],
                        1,
                        stdout="",
                        stderr="Failed to generate annotations: the document has no pages\n",
                    )
                self.assertEqual(cmd_args, ["get", "/Reading/Report.pdf"])
                self._make_zip(Path(cwd) / "Report.pdf.rmdoc", {"doc.pdf": pdf_bytes})
                return subprocess.CompletedProcess(["rmapi", *cmd_args], 0, stdout="", stderr="")

            rc, out, _ = self._run_get(["/Reading/Report.pdf", str(out_dir), "--annotations", "--json"], fake_rmapi)

            self.assertEqual(rc, 0)
            self.assertEqual(len(calls), 2)
            # Target keeps single .pdf suffix, not .pdf.pdf
            expected_pdf = out_dir / "Report.pdf"
            self.assertTrue(expected_pdf.is_file())
            self.assertEqual(expected_pdf.read_bytes(), pdf_bytes)
            self.assertEqual(list(out_dir.iterdir()), [expected_pdf])
            data = json.loads(out)
            self.assertEqual(data["saved_path"], str(expected_pdf))
            self.assertTrue(data["annotations_skipped"])

    def test_get_annotations_pagecount_zero_non_pdf_cleans_up_zip_and_errors(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            out_dir = Path(td)

            def fake_rmapi(cmd_args, cwd=None, **_kwargs):
                self._make_zip(
                    Path(cwd) / "Book.zip",
                    {
                        "abcd.content": json.dumps({"fileType": "epub", "pageCount": 0}),
                        "abcd.epub": b"epub-data",
                    },
                )
                return subprocess.CompletedProcess(
                    ["rmapi", *cmd_args],
                    1,
                    stdout="",
                    stderr="PageCount is 0.\n",
                )

            with self.assertRaises(ctl.RemarkableError) as ctx:
                self._run_get(["/Reading/Book", str(out_dir), "--annotations", "--json"], fake_rmapi)

            self.assertIn("does not contain an underlying PDF", str(ctx.exception))
            self.assertFalse((out_dir / "Book.zip").exists())

    def test_get_annotations_unrelated_error_does_not_fallback(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            out_dir = Path(td)

            def fake_rmapi(cmd_args, cwd=None, **_kwargs):
                return subprocess.CompletedProcess(
                    ["rmapi", *cmd_args],
                    1,
                    stdout="",
                    stderr="file doesn't exist\n",
                )

            with self.assertRaises(ctl.RemarkableError) as ctx:
                self._run_get(["/Reading/Missing", str(out_dir), "--annotations", "--json"], fake_rmapi)
            self.assertIn("file doesn't exist", str(ctx.exception))

    def test_get_annotations_normal_success_unchanged(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            out_dir = Path(td)

            def fake_rmapi(cmd_args, cwd=None, **_kwargs):
                (Path(cwd) / "Notes-annotations.pdf").write_bytes(b"%PDF-1.7\nannotated\n")
                return subprocess.CompletedProcess(["rmapi", *cmd_args], 0, stdout="", stderr="")

            rc, out, _ = self._run_get(["/Reading/Notes", str(out_dir), "--annotations", "--json"], fake_rmapi)
            self.assertEqual(rc, 0)
            data = json.loads(out)
            self.assertTrue(data["ok"])
            self.assertTrue(data["annotations"])
            self.assertNotIn("warning", data)
            self.assertNotIn("annotations_skipped", data)
            self.assertEqual(data["saved_path"], str(out_dir / "Notes-annotations.pdf"))


class TestRateLimitAndTypstSanitization(unittest.TestCase):
    def test_run_rmapi_retries_on_429_with_exponential_backoff(self) -> None:
        responses = [
            subprocess.CompletedProcess(
                ["rmapi", "-ni", "ls", "/"],
                1,
                stdout="",
                stderr="ERROR: auth.go:53: failed to create user token from device token request failed with status 429\n",
            ),
            subprocess.CompletedProcess(
                ["rmapi", "-ni", "ls", "/"],
                1,
                stdout="",
                stderr="ERROR: main.go:80: failed to mirror request failed with status 429\n",
            ),
            subprocess.CompletedProcess(["rmapi", "-ni", "ls", "/"], 0, stdout="[]", stderr=""),
        ]
        sleeps = []
        with mock.patch.object(ctl.subprocess, "run", side_effect=responses) as mock_run:
            with mock.patch.object(ctl.time, "sleep", side_effect=sleeps.append):
                res = ctl.run_rmapi(["ls", "/"], max_retries=3, retry_base_delay=1.5)
        self.assertEqual(res.returncode, 0)
        self.assertEqual(mock_run.call_count, 3)
        self.assertEqual(sleeps, [1.5, 3.0])

    def test_run_rmapi_does_not_retry_non_429_errors(self) -> None:
        fail = subprocess.CompletedProcess(
            ["rmapi", "-ni", "put", "a.pdf", "/Reading"],
            1,
            stdout="",
            stderr="entry already exists\n",
        )
        with mock.patch.object(ctl.subprocess, "run", return_value=fail) as mock_run:
            with mock.patch.object(ctl.time, "sleep") as mock_sleep:
                res = ctl.run_rmapi(["put", "a.pdf", "/Reading"], max_retries=3, retry_base_delay=1.0)
        self.assertEqual(res.returncode, 1)
        mock_run.assert_called_once()
        mock_sleep.assert_not_called()

    def test_upload_local_file_skips_mkdir_when_dir_exists(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            pdf = Path(td) / "Article.pdf"
            pdf.write_bytes(b"%PDF-1.7\n")
            calls = []

            def fake_rmapi(args, **_kwargs):
                calls.append(list(args))
                return subprocess.CompletedProcess(["rmapi", *args], 0, stdout="", stderr="")

            with mock.patch.object(ctl, "require_auth"):
                with mock.patch.object(ctl, "run_rmapi", side_effect=fake_rmapi):
                    info = ctl.upload_local_file(pdf, "/Meetovo/MCP Blogs")

        self.assertEqual(info["remote_path"], "/Meetovo/MCP Blogs/Article")
        self.assertEqual(calls, [["put", str(pdf), "/Meetovo/MCP Blogs"]])

    def test_upload_local_file_creates_missing_dir_on_demand(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            pdf = Path(td) / "Article.pdf"
            pdf.write_bytes(b"%PDF-1.7\n")
            calls = []

            def fake_rmapi(args, **_kwargs):
                calls.append(list(args))
                if args[0] == "put" and len(calls) == 1:
                    return subprocess.CompletedProcess(
                        ["rmapi", *args],
                        1,
                        stdout="",
                        stderr="directory doesn't exist\n",
                    )
                if args == ["mkdir", "/Meetovo/MCP Blogs"]:
                    return subprocess.CompletedProcess(["rmapi", *args], 0, stdout="", stderr="")
                return subprocess.CompletedProcess(["rmapi", *args], 0, stdout="", stderr="")

            with mock.patch.object(ctl, "require_auth"):
                with mock.patch.object(ctl, "run_rmapi", side_effect=fake_rmapi):
                    info = ctl.upload_local_file(pdf, "/Meetovo/MCP Blogs")

        self.assertEqual(info["remote_path"], "/Meetovo/MCP Blogs/Article")
        self.assertEqual(
            calls,
            [
                ["put", str(pdf), "/Meetovo/MCP Blogs"],
                ["mkdir", "/Meetovo/MCP Blogs"],
                ["put", str(pdf), "/Meetovo/MCP Blogs"],
            ],
        )

    def test_ensure_remote_dir_walks_parents_only_when_parent_missing(self) -> None:
        calls = []

        def fake_rmapi(args, **_kwargs):
            calls.append(list(args))
            if len(calls) == 1:
                return subprocess.CompletedProcess(
                    ["rmapi", *args],
                    1,
                    stdout="",
                    stderr="directory doesn't exist\n",
                )
            return subprocess.CompletedProcess(["rmapi", *args], 0, stdout="", stderr="")

        with mock.patch.object(ctl, "require_auth"):
            with mock.patch.object(ctl, "run_rmapi", side_effect=fake_rmapi):
                norm = ctl.ensure_remote_dir("/Meetovo/MCP Blogs")

        self.assertEqual(norm, "/Meetovo/MCP Blogs")
        self.assertEqual(
            calls,
            [
                ["mkdir", "/Meetovo/MCP Blogs"],
                ["mkdir", "/Meetovo"],
                ["mkdir", "/Meetovo/MCP Blogs"],
            ],
        )

    def test_sanitize_typst_body_strips_empty_and_dangling_links_outside_code(self) -> None:
        typst = (
            "= Intro\n"
            "<intro>\n"
            'Explore with AI#link()[Open in ChatGPT] and #link("")[Empty] and '
            "#link(<intro>)[Valid] and #link(<missing-anchor>)[Broken] and "
            '#link("https://example.com")[External]\n'
            "```typst\n"
            '#link()[Keep in fence] #link("")[Keep] #link(<missing-anchor>)[Keep]\n'
            "```\n"
            "Inline `#link()[keep]` stays.\n"
        )
        cleaned = ctl.sanitize_typst_body(typst)
        self.assertIn("Explore with AI#[Open in ChatGPT]", cleaned)
        self.assertIn("and #[Empty]", cleaned)
        self.assertIn("#link(<intro>)[Valid]", cleaned)
        self.assertIn("and #[Broken]", cleaned)
        self.assertIn('#link("https://example.com")[External]', cleaned)
        self.assertIn('#link()[Keep in fence] #link("")[Keep] #link(<missing-anchor>)[Keep]', cleaned)
        self.assertIn("Inline `#link()[keep]` stays.", cleaned)

    def test_cmd_send_urls_creates_dir_once_paces_and_continues_on_item_error(self) -> None:
        cfg = ctl.load_config()
        parser = ctl.build_parser()
        args = parser.parse_args([
            "send-urls",
            "https://example.com/1",
            "https://example.com/2",
            "https://example.com/3",
            "--dir",
            "/Meetovo/MCP Blogs",
            "--delay",
            "0.5",
            "--json",
        ])
        doc1 = ctl.ArticleDocument(title="One", markdown="Body 1", source_url="https://example.com/1")
        doc3 = ctl.ArticleDocument(title="Three", markdown="Body 3", source_url="https://example.com/3")
        sleeps = []
        ensure_dir_flags = []

        def fake_extract(url, **_kwargs):
            if url.endswith("/2"):
                raise ctl.RemarkableError("boom on 2")
            return doc1 if url.endswith("/1") else doc3

        def fake_render_upload(doc, **kwargs):
            ensure_dir_flags.append(kwargs.get("ensure_dir"))
            return {
                "ok": True,
                "title": doc.title,
                "author": "",
                "published": "",
                "source_url": doc.source_url,
                "remote_dir": "/Meetovo/MCP Blogs",
                "remote_path": f"/Meetovo/MCP Blogs/{doc.title}",
                "kept_pdf": "",
            }

        buf = io.StringIO()
        with mock.patch.object(ctl, "ensure_remote_dir", return_value="/Meetovo/MCP Blogs") as mock_mkdir:
            with mock.patch.object(ctl, "extract_url_with_fallback", side_effect=fake_extract):
                with mock.patch.object(ctl, "_render_and_upload_article_result", side_effect=fake_render_upload):
                    with mock.patch.object(ctl.time, "sleep", side_effect=sleeps.append):
                        with mock.patch.object(ctl.sys, "stdout", buf):
                            rc = ctl.cmd_send_urls(args, cfg)

        self.assertEqual(rc, 1)
        mock_mkdir.assert_called_once_with("/Meetovo/MCP Blogs")
        self.assertEqual(ensure_dir_flags, [False, False])
        self.assertEqual(sleeps, [0.5, 0.5])
        payload = json.loads(buf.getvalue())
        self.assertFalse(payload["ok"])
        self.assertEqual(payload["total"], 3)
        self.assertEqual(payload["succeeded"], 2)
        self.assertEqual(payload["failed"], 1)
        self.assertTrue(payload["results"][0]["ok"])
        self.assertFalse(payload["results"][1]["ok"])
        self.assertIn("boom on 2", payload["results"][1]["error"])
        self.assertTrue(payload["results"][2]["ok"])


class TestProgressReporting(unittest.TestCase):
    def _parse_steps(self, stderr_text: str):
        steps = []
        for line in stderr_text.splitlines():
            if line.startswith("progress "):
                steps.append(json.loads(line.removeprefix("progress ")))
        return steps

    def test_no_local_proxy_helpers(self) -> None:
        for forbidden in ("Counter", "_Proxy", "counted"):
            self.assertFalse(hasattr(ctl, forbidden), f"Unexpected proxy helper: {forbidden}")

    def test_put_progress_emits_upload_step_and_no_proxy_env(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            pdf = Path(td) / "Report.pdf"
            pdf.write_bytes(b"%PDF-1.7\n")
            seen_kwargs = []

            def fake_rmapi(args, **kwargs):
                seen_kwargs.append((list(args), kwargs))
                return subprocess.CompletedProcess(["rmapi", *args], 0, stdout="", stderr="")

            err_buf = io.StringIO()
            out_buf = io.StringIO()
            with (
                mock.patch.object(ctl, "require_auth"),
                mock.patch.object(ctl, "run_rmapi", side_effect=fake_rmapi),
                mock.patch.object(ctl.sys, "stdout", out_buf),
                mock.patch.object(ctl.sys, "stderr", err_buf),
            ):
                rc = ctl.main(["put", str(pdf), "/Inbox", "--progress", "--json"])
            self.assertEqual(rc, 0)
            self.assertEqual(self._parse_steps(err_buf.getvalue()), [{"step": "upload"}])
            self.assertNotIn("env", seen_kwargs[0][1])

            # Without --progress, nothing is written to stderr
            err_quiet = io.StringIO()
            with (
                mock.patch.object(ctl, "require_auth"),
                mock.patch.object(ctl, "run_rmapi", side_effect=fake_rmapi),
                mock.patch.object(ctl.sys, "stdout", io.StringIO()),
                mock.patch.object(ctl.sys, "stderr", err_quiet),
            ):
                rc = ctl.main(["put", str(pdf), "/Inbox", "--json"])
            self.assertEqual(rc, 0)
            self.assertEqual(self._parse_steps(err_quiet.getvalue()), [])

    def test_put_progress_missing_dir_reports_connect_and_retry_upload(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            pdf = Path(td) / "Report.pdf"
            pdf.write_bytes(b"%PDF-1.7\n")
            calls = 0

            def fake_rmapi(args, **_kwargs):
                nonlocal calls
                calls += 1
                if calls == 1:
                    return subprocess.CompletedProcess(["rmapi", *args], 1, stdout="", stderr="directory doesn't exist\n")
                return subprocess.CompletedProcess(["rmapi", *args], 0, stdout="", stderr="")

            err_buf = io.StringIO()
            with (
                mock.patch.object(ctl, "require_auth"),
                mock.patch.object(ctl, "run_rmapi", side_effect=fake_rmapi),
                mock.patch.object(ctl.sys, "stdout", io.StringIO()),
                mock.patch.object(ctl.sys, "stderr", err_buf),
            ):
                rc = ctl.main(["put", str(pdf), "/NewDir", "--progress", "--json"])
            self.assertEqual(rc, 0)
            self.assertEqual(self._parse_steps(err_buf.getvalue()), [{"step": "upload"}, {"step": "connect"}, {"step": "upload"}])

    def test_get_progress_download_and_convert_fallback(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            out_dir = Path(td)

            def fake_normal(cmd_args, cwd=None, **_kwargs):
                (Path(cwd) / "Paper.rmdoc").write_bytes(b"raw")
                return subprocess.CompletedProcess(["rmapi", *cmd_args], 0, stdout="", stderr="")

            err_buf = io.StringIO()
            with (
                mock.patch.object(ctl, "require_auth"),
                mock.patch.object(ctl, "run_rmapi", side_effect=fake_normal),
                mock.patch.object(ctl.sys, "stdout", io.StringIO()),
                mock.patch.object(ctl.sys, "stderr", err_buf),
            ):
                rc = ctl.main(["get", "/Reading/Paper", str(out_dir), "--progress", "--json"])
            self.assertEqual(rc, 0)
            self.assertEqual(self._parse_steps(err_buf.getvalue()), [{"step": "download"}])

            def fake_zero_pages(cmd_args, cwd=None, **_kwargs):
                with zipfile.ZipFile(Path(cwd) / "Zero.zip", "w") as zf:
                    zf.writestr("doc.pdf", b"%PDF-1.7\n")
                return subprocess.CompletedProcess(["rmapi", *cmd_args], 1, stdout="", stderr="PageCount is 0.\n")

            err_buf2 = io.StringIO()
            with (
                mock.patch.object(ctl, "require_auth"),
                mock.patch.object(ctl, "run_rmapi", side_effect=fake_zero_pages),
                mock.patch.object(ctl.sys, "stdout", io.StringIO()),
                mock.patch.object(ctl.sys, "stderr", err_buf2),
            ):
                rc = ctl.main(["get", "/Reading/Zero", str(out_dir), "--annotations", "--progress", "--json"])
            self.assertEqual(rc, 0)
            self.assertEqual(self._parse_steps(err_buf2.getvalue()), [{"step": "download"}, {"step": "convert"}])

    def test_send_md_url_and_browser_progress_steps(self) -> None:
        doc = ctl.ArticleDocument(title="Essay", markdown="# Essay\n\nBody.", source_url="https://example.org/essay")

        def fake_render(_doc, pdf_path, **_kwargs):
            pdf_path.write_bytes(b"%PDF-1.7\n")

        def fake_rmapi(args, **_kwargs):
            return subprocess.CompletedProcess(["rmapi", *args], 0, stdout="", stderr="")

        with tempfile.TemporaryDirectory() as td:
            md = Path(td) / "note.md"
            md.write_text("# Note\n\nHello.\n", encoding="utf-8")

            for argv, expected in [
                (["send-md", str(md), "--dir", "/Reading", "--progress", "--json"], ["typeset", "upload"]),
                (["send-url", "https://example.org/essay", "--dir", "/Reading", "--progress", "--json"], ["read", "typeset", "upload"]),
                (["send-browser", "--dir", "/Reading", "--progress", "--json"], ["read", "typeset", "upload"]),
            ]:
                err_buf = io.StringIO()
                with (
                    mock.patch.object(ctl, "require_auth"),
                    mock.patch.object(ctl, "extract_url_with_fallback", return_value=doc),
                    mock.patch.object(ctl, "get_browser_active_tab", return_value={"found": True, "url": doc.source_url}),
                    mock.patch.object(ctl, "extract_browser_active_tab", return_value=doc),
                    mock.patch.object(ctl, "render_article_to_pdf", side_effect=fake_render),
                    mock.patch.object(ctl, "run_rmapi", side_effect=fake_rmapi),
                    mock.patch.object(ctl.sys, "stdout", io.StringIO()),
                    mock.patch.object(ctl.sys, "stderr", err_buf),
                ):
                    rc = ctl.main(argv)
                self.assertEqual(rc, 0, argv)
                self.assertEqual([s["step"] for s in self._parse_steps(err_buf.getvalue())], expected, argv)


if __name__ == "__main__":
    unittest.main()
