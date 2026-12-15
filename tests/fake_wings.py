#!/usr/bin/env python3
"""Faux Wings pour la CI : répond comme l'API de Wings aux appels du panel
(informations système, création de serveur) et journalise chaque requête."""
import json
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer


class Handler(BaseHTTPRequestHandler):
    def _reply(self, code, body=None):
        data = json.dumps(body).encode() if body is not None else b""
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _log(self):
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length).decode(errors="replace") if length else ""
        auth = "bearer" if self.headers.get("Authorization", "").startswith("Bearer ") else "none"
        print(f"{self.command} {self.path} auth={auth} {body}", flush=True)

    def do_GET(self):
        self._log()
        if self.path.startswith("/api/system"):
            self._reply(200, {"architecture": "amd64", "cpu_count": 4, "kernel_version": "ci",
                              "os": "linux", "version": "1.11.13"})
        else:
            self._reply(200, {})

    def do_POST(self):
        self._log()
        self._reply(202 if self.path == "/api/servers" else 204)

    do_PATCH = do_POST
    do_DELETE = do_POST

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    HTTPServer(("127.0.0.1", int(sys.argv[1] if len(sys.argv) > 1 else 8080)), Handler).serve_forever()
