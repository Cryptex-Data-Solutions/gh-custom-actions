"""Fake Slack webhook for test-notify-slack.yml.

usage: listener.py <capture_dir> <port>
POST /ok   -> 200 "ok"
POST /fail -> 500 "boom"
Each request body is saved as <capture_dir>/<NNN>.json (NNN = 001, 002, ...).
"""
import http.server
import os
import sys

capture_dir = sys.argv[1]
port = int(sys.argv[2])


class Handler(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        body = self.rfile.read(length)
        n = len(os.listdir(capture_dir)) + 1
        with open(os.path.join(capture_dir, "%03d.json" % n), "wb") as f:
            f.write(body)
        code, reply = (500, b"boom") if self.path == "/fail" else (200, b"ok")
        self.send_response(code)
        self.send_header("Content-Length", str(len(reply)))
        self.end_headers()
        self.wfile.write(reply)

    def log_message(self, fmt, *args):
        sys.stderr.write("listener: " + (fmt % args) + "\n")


http.server.HTTPServer(("127.0.0.1", port), Handler).serve_forever()
