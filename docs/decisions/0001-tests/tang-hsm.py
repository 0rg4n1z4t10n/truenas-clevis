#!/usr/bin/env python3
"""Stand-ins for a Tang server whose exchange key lives in a secure element.

Forwards to a real tangd and rewrites the point in /rec/ replies:
  pass      unchanged
  flip      always the negated point (p - y)
  even      drops Y, then rebuilds it from X alone and always picks the even
            root, like a server that only gets X from ECDH (right half the time)
  junk      a random point on the curve (wrong key for both candidates)
  offcurve  X from the server, Y + 1
  notjson / http500 / hang   broken servers

Usage: tang-hsm.py LISTEN_PORT UPSTREAM_URL MODE
"""
import base64, json, secrets, sys, time, urllib.error, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

C = {  # p, b, size
    "P-256": (2**256-2**224+2**192+2**96-1, 0x5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b, 32),
    "P-384": (2**384-2**128-2**96+2**32-1, 0xb3312fa7e23ee7e4988e056be3f82d19181d9c6efe8141120314088f5013875ac656398d8a2ed19d2a85c8edd3ec2aef, 48),
    "P-521": (2**521-1, 0x51953eb9618e1c9a1f929a21a0b68540eea2da725b99b315f3b8b489918ef109e156193951ec7e937b1652c0bd3bb1bf073573df883d2c34f1ef451fd46b503f00, 66),
}


def dec(s):
    return int.from_bytes(base64.urlsafe_b64decode(s + "=" * (-len(s) % 4)), "big")


def enc(n, size):
    return base64.urlsafe_b64encode(n.to_bytes(size, "big")).rstrip(b"=").decode()


def root(x, p, b):
    r = (x**3 - 3 * x + b) % p
    y = pow(r, (p + 1) // 4, p)
    return y if y * y % p == r else None


def rewrite(body, mode):
    j = json.loads(body)
    p, b, size = C[j["crv"]]
    x, y = dec(j["x"]), dec(j["y"])
    if mode == "flip":
        y = p - y
    elif mode == "even":
        y = root(x, p, b)
        y = y if y % 2 == 0 else p - y
    elif mode == "junk":
        y = None
        while y is None:
            x = secrets.randbelow(p)
            y = root(x, p, b)
    elif mode == "offcurve":
        y = (y + 1) % p
    j["x"], j["y"] = enc(x, size), enc(y, size)
    return json.dumps(j).encode()


class H(BaseHTTPRequestHandler):
    def go(self, data=None):
        rec = self.command == "POST"
        if rec and MODE == "hang":
            time.sleep(3600)
        req = urllib.request.Request(UP + self.path, data=data, method=self.command,
                                     headers={"Content-Type": "application/jwk+json"})
        try:
            with urllib.request.urlopen(req) as r:
                st, body = r.status, r.read()
        except urllib.error.HTTPError as x:
            st, body = x.code, x.read()
        if rec and st == 200:
            if MODE == "notjson":
                body = b"<html>"
            elif MODE == "http500":
                st = 500
            else:
                body = rewrite(body, MODE)
        self.send_response(st)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self.go()

    def do_POST(self):
        self.go(self.rfile.read(int(self.headers["Content-Length"])))

    def log_message(self, *a):
        pass


if __name__ == "__main__":
    PORT, UP, MODE = int(sys.argv[1]), sys.argv[2], sys.argv[3]
    ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
