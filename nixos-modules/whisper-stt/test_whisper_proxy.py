"""Unit tests for whisper_proxy.py (lazy start, /v1/models, forwarding, idle reaping)."""

from __future__ import annotations

import http.client
import json
import socket
import sys
import tempfile
import textwrap
import threading
import time
import unittest
from pathlib import Path

from whisper_proxy import BackendManager, WhisperProxyServer


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return int(s.getsockname()[1])


FAKE_BACKEND_SCRIPT = textwrap.dedent(
    """
    import json
    import sys
    import time
    from http.server import BaseHTTPRequestHandler, HTTPServer

    port = int(sys.argv[1])


    class Handler(BaseHTTPRequestHandler):
        def log_message(self, fmt, *args):
            pass

        def do_GET(self):
            if self.path == "/health":
                raw = b'{"status":"ok"}'
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(raw)))
                self.end_headers()
                self.wfile.write(raw)
                return
            self.send_response(404)
            self.end_headers()

        def do_POST(self):
            length = int(self.headers.get("Content-Length", "0"))
            body = self.rfile.read(length)
            if body == b"hang":
                time.sleep(2.0)
            raw = json.dumps({"text": f"len={len(body)} ct={self.headers.get('Content-Type')}"}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)


    HTTPServer(("127.0.0.1", port), Handler).serve_forever()
    """
)


class WhisperProxyTest(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self._script = Path(self._tmp.name) / "fake_backend.py"
        self._script.write_text(FAKE_BACKEND_SCRIPT, encoding="utf-8")
        self.backend_port = free_port()
        self.proxy_port = free_port()
        self.manager = BackendManager(
            cmd=[sys.executable, str(self._script), str(self.backend_port)],
            backend_host="127.0.0.1",
            backend_port=self.backend_port,
            idle_timeout_secs=0.8,
            startup_timeout_secs=5.0,
            request_timeout_secs=0.25,
        )
        self.server = WhisperProxyServer(
            ("127.0.0.1", self.proxy_port), self.manager, "whisper-v3:turbo"
        )
        self.manager.start_reaper()
        self._thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self._thread.start()

    def tearDown(self) -> None:
        self.server.shutdown()
        self.server.server_close()
        self.manager.shutdown()
        self._tmp.cleanup()

    def _request(
        self, method: str, path: str, body: bytes | None = None, content_type: str = "text/plain"
    ) -> tuple[int, dict[str, object]]:
        conn = http.client.HTTPConnection("127.0.0.1", self.proxy_port, timeout=5.0)
        try:
            headers = {}
            if body is not None:
                headers["Content-Type"] = content_type
                headers["Content-Length"] = str(len(body))
            conn.request(method, path, body=body, headers=headers)
            resp = conn.getresponse()
            data = json.loads(resp.read().decode("utf-8"))
            return resp.status, data
        finally:
            conn.close()

    def test_models_probe_does_not_wake_backend(self) -> None:
        status, data = self._request("GET", "/v1/models")
        self.assertEqual(status, 200)
        self.assertEqual(data["data"][0]["id"], "whisper-v3:turbo")  # type: ignore[index]
        self.assertFalse(self.manager.backend_running)

        h_status, h_data = self._request("GET", "/health")
        self.assertEqual(h_status, 200)
        self.assertFalse(h_data["backend_running"])

    def test_lazy_start_forward_and_idle_reap(self) -> None:
        status, data = self._request(
            "POST",
            "/v1/audio/transcriptions",
            body=b"fake-wav-bytes",
            content_type="multipart/form-data; boundary=abc",
        )
        self.assertEqual(status, 200)
        self.assertEqual(data["text"], "len=14 ct=multipart/form-data; boundary=abc")
        self.assertTrue(self.manager.backend_running)

        # Wait past idle_timeout_secs (0.8s) + reaper interval (0.25s)
        deadline = time.monotonic() + 3.0
        while self.manager.backend_running and time.monotonic() < deadline:
            time.sleep(0.05)
        self.assertFalse(self.manager.backend_running)

    def test_explicit_unload_stops_backend(self) -> None:
        status, _ = self._request("POST", "/v1/audio/transcriptions", body=b"abc")
        self.assertEqual(status, 200)
        self.assertTrue(self.manager.backend_running)

        u_status, u_data = self._request("POST", "/unload")
        self.assertEqual(u_status, 200)
        self.assertTrue(u_data["unloaded"])
        self.assertFalse(self.manager.backend_running)

    def test_forwarding_timeout_terminates_wedged_backend_and_recovers(self) -> None:
        status, data = self._request("POST", "/v1/audio/transcriptions", body=b"hang")
        self.assertEqual(status, 502)
        self.assertIn("error", data)
        self.assertFalse(self.manager.backend_running)

        ok_status, ok_data = self._request("POST", "/v1/audio/transcriptions", body=b"ok")
        self.assertEqual(ok_status, 200)
        self.assertEqual(ok_data["text"], "len=2 ct=text/plain")
        self.assertTrue(self.manager.backend_running)


if __name__ == "__main__":
    unittest.main()
