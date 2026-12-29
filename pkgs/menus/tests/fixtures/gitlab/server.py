#!/usr/bin/env python3
"""A made up GitLab on this machine, to try the menu in the sandbox: server.py PORT [SECONDS] [review=STATUS]
The token is `fake-token`. SECONDS is how long an answer takes, and STATUS is what the list of reviews fails with."""
import pathlib
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = pathlib.Path(__file__).parent
SLOW = float(sys.argv[2]) if len(sys.argv) > 2 else 0.3
FAILS = int(sys.argv[3].partition("=")[2]) if len(sys.argv) > 3 else 0


class GitLab(BaseHTTPRequestHandler):
    def do_GET(self):
        time.sleep(SLOW)
        kind = "assigned" if "assignee_username=" in self.path else "review"
        status = 401 if self.headers.get("PRIVATE-TOKEN") != "fake-token" else FAILS if FAILS and kind == "review" else 200
        text = (HERE / f"{kind}.json").read_bytes() if status == 200 else b'{"message": "no"}'
        self.send_response(status)
        self.send_header("Content-Length", str(len(text)))
        self.end_headers()
        self.wfile.write(text)

    def log_message(self, *_):
        pass


ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), GitLab).serve_forever()
