import io
import json
import os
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


if __name__ == "__main__":
    unittest.main()
