import hashlib
import io
import json
import os
import subprocess
import tempfile
import unittest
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


if __name__ == "__main__":
    unittest.main()
