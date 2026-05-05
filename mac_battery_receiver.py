#!/usr/bin/env python3
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import time


LAST_STATUS = {
    "ok": False,
    "message": "no update yet",
    "timestampMs": int(time.time() * 1000),
}


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        global LAST_STATUS
        if self.path != "/update":
            self.send_response(404)
            self.end_headers()
            return

        length = int(self.headers.get("Content-Length", "0"))
        body = self.rfile.read(length).decode("utf-8", errors="replace")
        try:
            LAST_STATUS = json.loads(body)
        except json.JSONDecodeError:
            LAST_STATUS = {"ok": False, "message": body, "timestampMs": int(time.time() * 1000)}

        print(json.dumps(LAST_STATUS, ensure_ascii=False), flush=True)
        self.send_response(200)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.end_headers()
        self.wfile.write(b'{"ok":true}\n')

    def do_GET(self):
        if self.path not in ("/", "/battery"):
            self.send_response(404)
            self.end_headers()
            return
        body = json.dumps(LAST_STATUS, ensure_ascii=False, indent=2).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, fmt, *args):
        return


if __name__ == "__main__":
    server = ThreadingHTTPServer(("0.0.0.0", 8766), Handler)
    print("Listening on http://0.0.0.0:8766/update", flush=True)
    server.serve_forever()
