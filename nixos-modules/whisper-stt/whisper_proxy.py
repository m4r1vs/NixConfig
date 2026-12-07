"""Idle-reaping OpenAI-compatible HTTP proxy for whisper.cpp's whisper-server.

Listens on a loopback port for `npu-dictate`:
  - `GET /v1/models` and `GET /health` reply HTTP 200 immediately without
    waking `whisper-server` (so liveness probes never allocate GPU VRAM).
  - `POST /v1/audio/transcriptions` lazily spawns `whisper-server` on an
    internal loopback port, forwards the raw multipart body verbatim, and
    serializes requests to match whisper.cpp's single-engine contract.
  - `POST /unload` immediately stops `whisper-server` (e.g. from game-mode).
  - A background reaper terminates `whisper-server` after `idle_timeout_secs`
    without requests, reclaiming 100% of GPU VRAM when idle.
"""

from __future__ import annotations

import argparse
import http.client
import json
import logging
import signal
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Sequence

log = logging.getLogger("whisper-stt-proxy")


class BackendManager:
    """Owns the on-demand `whisper-server` child process and its idle timer."""

    def __init__(
        self,
        cmd: Sequence[str],
        backend_host: str,
        backend_port: int,
        idle_timeout_secs: float,
        startup_timeout_secs: float = 30.0,
        request_timeout_secs: float = 60.0,
    ) -> None:
        self._cmd = list(cmd)
        self._backend_host = backend_host
        self._backend_port = backend_port
        self._idle_timeout_secs = max(0.0, float(idle_timeout_secs))
        self._startup_timeout_secs = startup_timeout_secs
        self._request_timeout_secs = request_timeout_secs

        self._lock = threading.Lock()
        self._proc: subprocess.Popen[bytes] | None = None
        self._last_used: float = 0.0
        self._stop_event = threading.Event()
        self._reaper: threading.Thread | None = None

    @property
    def backend_running(self) -> bool:
        with self._lock:
            return self._proc is not None and self._proc.poll() is None

    def start_reaper(self) -> None:
        if self._idle_timeout_secs <= 0.0:
            return
        self._reaper = threading.Thread(
            target=self._reaper_loop,
            name="whisper-idle-reaper",
            daemon=True,
        )
        self._reaper.start()

    def _reaper_loop(self) -> None:
        poll_interval = min(5.0, max(0.25, self._idle_timeout_secs / 4.0))
        while not self._stop_event.wait(poll_interval):
            with self._lock:
                if self._proc is None:
                    continue
                if self._proc.poll() is not None:
                    self._proc = None
                    continue
                idle = time.monotonic() - self._last_used
                if idle >= self._idle_timeout_secs:
                    log.info(
                        "whisper-server idle for %.1fs (>= %.1fs); stopping to free VRAM",
                        idle,
                        self._idle_timeout_secs,
                    )
                    self._stop_locked()

    def _wait_ready_locked(self) -> None:
        deadline = time.monotonic() + self._startup_timeout_secs
        while time.monotonic() < deadline:
            if self._proc is None or self._proc.poll() is not None:
                rc = None if self._proc is None else self._proc.returncode
                self._proc = None
                raise RuntimeError(f"whisper-server exited during startup (code {rc})")
            conn: http.client.HTTPConnection | None = None
            try:
                conn = http.client.HTTPConnection(
                    self._backend_host, self._backend_port, timeout=1.0
                )
                conn.request("GET", "/health")
                resp = conn.getresponse()
                resp.read()
                if 200 <= resp.status < 300:
                    return
            except OSError:
                pass
            finally:
                if conn is not None:
                    conn.close()
            time.sleep(0.025)
        self._stop_locked()
        raise TimeoutError(
            f"whisper-server did not become ready within {self._startup_timeout_secs:.0f}s"
        )

    def _ensure_started_locked(self) -> None:
        if self._proc is not None and self._proc.poll() is None:
            return
        t0 = time.monotonic()
        log.info("starting whisper-server: %s", " ".join(self._cmd))
        self._proc = subprocess.Popen(self._cmd)
        self._wait_ready_locked()
        log.info("whisper-server ready in %.0f ms", (time.monotonic() - t0) * 1000.0)

    def _stop_locked(self) -> bool:
        if self._proc is None:
            return False
        proc = self._proc
        self._proc = None
        if proc.poll() is not None:
            return False
        proc.terminate()
        try:
            proc.wait(timeout=5.0)
        except subprocess.TimeoutExpired:
            log.warning("whisper-server did not exit on SIGTERM; sending SIGKILL")
            proc.kill()
            proc.wait(timeout=5.0)
        return True

    def unload(self) -> bool:
        with self._lock:
            stopped = self._stop_locked()
            if stopped:
                log.info("whisper-server unloaded on request")
            return stopped

    def shutdown(self) -> None:
        self._stop_event.set()
        with self._lock:
            self._stop_locked()

    def forward_transcription(
        self, path: str, content_type: str, body: bytes
    ) -> tuple[int, str, bytes]:
        with self._lock:
            self._ensure_started_locked()
            self._last_used = time.monotonic()
            conn = http.client.HTTPConnection(
                self._backend_host,
                self._backend_port,
                timeout=self._request_timeout_secs,
            )
            try:
                headers = {
                    "Content-Type": content_type,
                    "Content-Length": str(len(body)),
                }
                conn.request("POST", path, body=body, headers=headers)
                resp = conn.getresponse()
                resp_body = resp.read()
                resp_type = resp.getheader("Content-Type", "application/json")
                self._last_used = time.monotonic()
                return resp.status, resp_type, resp_body
            except Exception:
                # If the backend died mid-request, clean it up so the next
                # request starts a fresh process.
                if self._proc is not None and self._proc.poll() is not None:
                    self._proc = None
                raise
            finally:
                conn.close()


class WhisperProxyServer(ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True

    def __init__(
        self,
        server_address: tuple[str, int],
        manager: BackendManager,
        model_name: str,
    ) -> None:
        self.manager = manager
        self.model_name = model_name
        super().__init__(server_address, ProxyHandler)


class ProxyHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt: str, *args: object) -> None:
        log.debug("%s - " + fmt, self.address_string(), *args)

    def _send_json(self, status: int, payload: dict[str, object]) -> None:
        raw = json.dumps(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self) -> None:  # noqa: N802
        server: WhisperProxyServer = self.server  # type: ignore[assignment]
        path = self.path.split("?", 1)[0]
        if path == "/v1/models":
            self._send_json(
                200,
                {
                    "object": "list",
                    "data": [{"id": server.model_name, "object": "model"}],
                },
            )
            return
        if path == "/health":
            self._send_json(
                200,
                {
                    "status": "ok",
                    "backend_running": server.manager.backend_running,
                },
            )
            return
        self._send_json(404, {"error": {"message": f"not found: {path}"}})

    def do_POST(self) -> None:  # noqa: N802
        server: WhisperProxyServer = self.server  # type: ignore[assignment]
        path = self.path.split("?", 1)[0]
        if path == "/unload":
            unloaded = server.manager.unload()
            self._send_json(200, {"status": "ok", "unloaded": unloaded})
            return
        if path != "/v1/audio/transcriptions":
            self._send_json(404, {"error": {"message": f"not found: {path}"}})
            return

        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            self._send_json(400, {"error": {"message": "invalid Content-Length"}})
            return
        if length <= 0:
            self._send_json(400, {"error": {"message": "empty request body"}})
            return

        body = self.rfile.read(length)
        content_type = self.headers.get("Content-Type", "application/octet-stream")
        try:
            status, resp_type, resp_body = server.manager.forward_transcription(
                "/v1/audio/transcriptions", content_type, body
            )
        except Exception as exc:
            log.error("transcription failed: %s", exc)
            self._send_json(
                502,
                {"error": {"message": str(exc), "type": "backend_error"}},
            )
            return

        self.send_response(status)
        self.send_header("Content-Type", resp_type)
        self.send_header("Content-Length", str(len(resp_body)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(resp_body)


def build_whisper_cmd(args: argparse.Namespace) -> list[str]:
    return [
        args.whisper_server,
        "--host",
        args.host,
        "--port",
        str(args.backend_port),
        "--inference-path",
        "/v1/audio/transcriptions",
        "-l",
        "auto",
        "-t",
        str(args.threads),
        "-m",
        args.model_path,
    ]


def parse_args(argv: Sequence[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Idle-reaping OpenAI-compatible HTTP proxy for whisper-server"
    )
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=52625)
    parser.add_argument("--backend-port", type=int, default=52626)
    parser.add_argument("--whisper-server", required=True)
    parser.add_argument("--model-path", required=True)
    parser.add_argument("--model-name", default="whisper-v3:turbo")
    parser.add_argument("--threads", type=int, default=4)
    parser.add_argument("--idle-timeout-secs", type=float, default=300.0)
    parser.add_argument("--startup-timeout-secs", type=float, default=30.0)
    parser.add_argument("--request-timeout-secs", type=float, default=60.0)
    parser.add_argument("--debug", action="store_true")
    return parser.parse_args(argv)


def main(argv: Sequence[str] | None = None) -> int:
    args = parse_args(argv)
    logging.basicConfig(
        level=logging.DEBUG if args.debug else logging.INFO,
        format="%(levelname)s %(name)s: %(message)s",
        stream=sys.stderr,
    )

    manager = BackendManager(
        cmd=build_whisper_cmd(args),
        backend_host=args.host,
        backend_port=args.backend_port,
        idle_timeout_secs=args.idle_timeout_secs,
        startup_timeout_secs=args.startup_timeout_secs,
        request_timeout_secs=args.request_timeout_secs,
    )
    server = WhisperProxyServer((args.host, args.port), manager, args.model_name)
    manager.start_reaper()

    def handle_signal(signum: int, _frame: object) -> None:
        log.info("received signal %d; shutting down", signum)
        threading.Thread(target=server.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, handle_signal)
    signal.signal(signal.SIGINT, handle_signal)

    log.info(
        "listening on http://%s:%d (backend :%d, idle_timeout=%.0fs)",
        args.host,
        args.port,
        args.backend_port,
        args.idle_timeout_secs,
    )
    try:
        server.serve_forever()
    finally:
        server.server_close()
        manager.shutdown()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
