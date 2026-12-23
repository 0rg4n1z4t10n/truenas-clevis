#!/usr/bin/env python3
"""Reverse proxy for a Tang server that negates every recovered point.

A Tang server whose exchange key lives in a secure element only gets the X
coordinate of the shared point from ECDH and has to rebuild Y, so it may
return the negated point (latchset/tang#159). This proxy behaves like such a
server: it forwards everything to a real Tang server and flips Y in replies
to /rec/ requests. Only the standard library is used.

Usage: tang-flip.py LISTEN_PORT UPSTREAM_URL
"""

import base64
import json
import sys
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

CURVES = {
    "P-256": (2**256 - 2**224 + 2**192 + 2**96 - 1, 32),
    "P-384": (2**384 - 2**128 - 2**96 + 2**32 - 1, 48),
    "P-521": (2**521 - 1, 66),
}


def b64d(s):
    return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))


def b64e(b):
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def flip(body):
    jwk = json.loads(body)
    p, size = CURVES[jwk["crv"]]
    y = int.from_bytes(b64d(jwk["y"]), "big")
    jwk["y"] = b64e(((p - y) % p).to_bytes(size, "big"))
    return json.dumps(jwk).encode()


class Handler(BaseHTTPRequestHandler):
    upstream = ""

    def forward(self, data=None):
        req = urllib.request.Request(
            self.upstream + self.path,
            data=data,
            method=self.command,
            headers={"Content-Type": self.headers.get("Content-Type", "")},
        )
        try:
            with urllib.request.urlopen(req, timeout=30) as res:
                status, ctype, body = res.status, res.headers.get("Content-Type"), res.read()
        except urllib.error.HTTPError as err:
            status, ctype, body = err.code, err.headers.get("Content-Type"), err.read()
        if status == 200 and self.command == "POST" and self.path.startswith("/rec/"):
            body = flip(body)
        self.send_response(status)
        if ctype:
            self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self.forward()

    def do_POST(self):
        self.forward(self.rfile.read(int(self.headers.get("Content-Length", 0))))

    def log_message(self, fmt, *args):
        sys.stderr.write("tang-flip: " + fmt % args + "\n")


def main():
    port, Handler.upstream = int(sys.argv[1]), sys.argv[2].rstrip("/")
    ThreadingHTTPServer(("0.0.0.0", port), Handler).serve_forever()


if __name__ == "__main__":
    main()
