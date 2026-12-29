#!/usr/bin/env python3
"""A made up Hue bridge on this machine, to try the menu in the sandbox: bridge.py PORT [SECONDS]
It begins with home.json and does what it is told. The key is `fake-key`. Each PUT is printed, and SECONDS is how
long an answer takes. A path that is a line of the file `broken` in the working directory fails."""
import json
import pathlib
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HOME = json.loads((pathlib.Path(__file__).parent / "home.json").read_text())
SLOW = float(sys.argv[2]) if len(sys.argv) > 2 else 0.05


def change(kind, one, body):
    for key in ("on", "dimming"):
        if key in body and key in one:
            one[key] = {**one.get(key, {}), **body[key]}
    room = next((r for r in HOME["room"] if any(s["rid"] == one["id"] for s in r["services"])), None)
    if kind == "grouped_light" and room:
        devices = [child["rid"] for child in room["children"]]
        for light in HOME["light"]:
            if light["owner"]["rid"] in devices:
                change("light", light, body)
    if "recall" in body:
        for other in HOME["scene"] + HOME["smart_scene"]:
            if other["group"] == one["group"]:
                if "status" in other:
                    other["status"]["active"] = "static" if other is one else "inactive"
                else:
                    other["state"] = "active" if other is one else "inactive"
        room = next(r for r in HOME["room"] if r["id"] == one["group"]["rid"])
        group = room["services"][-1]["rid"]
        change("grouped_light", next(g for g in HOME["grouped_light"] if g["id"] == group), {"on": {"on": True}})
    elif "dimming" in body and room:
        for scene in HOME["scene"]:
            if scene["group"]["rid"] == room["id"]:
                scene["status"]["active"] = "inactive"


class Bridge(BaseHTTPRequestHandler):
    def answer(self, status, data=(), errors=()):
        text = json.dumps({"errors": list(errors), "data": list(data)}).encode()
        self.send_response(status)
        self.send_header("Content-Length", str(len(text)))
        self.end_headers()
        self.wfile.write(text)

    def path_or_error(self):
        time.sleep(SLOW)
        path = self.path.removeprefix("/clip/v2/resource/")
        broken = pathlib.Path("broken")
        if self.headers.get("hue-application-key") != "fake-key":
            self.answer(403)
        elif broken.exists() and path in broken.read_text().split():
            self.answer(503, errors=[{"description": "device is unreachable"}])
        else:
            return path

    def do_GET(self):
        path = self.path_or_error()
        if path:
            self.answer(200, HOME[path])

    def do_PUT(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        path = self.path_or_error()
        if path:
            print("PUT", path, json.dumps(body), flush=True)
            kind, name = path.split("/")
            change(kind, next(one for one in HOME[kind] if one["id"] == name), body)
            self.answer(200)

    def log_message(self, *_):
        pass


ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Bridge).serve_forever()
