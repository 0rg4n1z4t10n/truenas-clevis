#!/usr/bin/env python3
"""Runs every client from setup.sh against every server, on the same JWEs.

Usage: LAB=lab python3 matrix.py OUTPUT.md
"""
import concurrent.futures
import json
import os
import pathlib
import signal
import subprocess
import sys
import tempfile
import time

LAB = pathlib.Path(os.environ.get("LAB", "lab")).resolve()
HERE = pathlib.Path(__file__).resolve().parent
TMP = pathlib.Path(tempfile.mkdtemp())
TANGD = os.environ.get("TANGD", "/usr/libexec/tangd")
MODES = ["pass", "flip", "even", "junk", "offcurve", "notjson", "http500", "hang"]
CURVES = ["P-521", "P-256", "P-384"]
# (column title, clevis, jose)
CLIENTS = [
    ("stock 23, jose 14", "stock", "v14"), ("stock 26, jose 16", "v26", "v16"),
    ("original PoC", "poc", "poc"),
    ("A (v0.0.6)", "A", "A"), ("A, jose 16", "A", "A16"),
    ("review snippet", "review", "A"),
    ("B, jose 13", "B", "v13"), ("B, jose 14", "B", "v14"), ("B, jose 16", "B", "v16"),
    ("B on clevis 26, jose 16", "B26", "v16"),
]
ES, KW = ("stock", "v14"), ("A", "A")
TEXT = b"correct horse battery staple"
BIN = bytes(range(1, 20)) + b"\0\0x\0" + bytes(range(200, 220)) + b"\n\n"
procs, port, adv = [], {}, {}


def env(clevis, jose):
    return {"PATH": f"{LAB}/bin/{clevis}:{LAB}/jose-{jose}/bin:/usr/sbin:/usr/bin:/sbin:/bin",
            "LD_LIBRARY_PATH": f"{LAB}/jose-{jose}/lib", "HOME": str(TMP), "TMPDIR": str(TMP)}


def run(args, data, e, timeout):
    p = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                         env=e, start_new_session=True)
    try:
        return p.communicate(data, timeout)[0], p.returncode
    except subprocess.TimeoutExpired:
        os.killpg(p.pid, signal.SIGKILL)
        p.communicate()
        return b"", "hangs"


def start_servers():
    n = 18000
    for c in CURVES:
        db = TMP / c
        db.mkdir()
        for name, alg in (("sig", {"alg": "ES512"}), ("exc", {"alg": "ECMR", "crv": c})):
            subprocess.run(["jose", "jwk", "gen", "-i", json.dumps(alg), "-o", str(db / f"{name}.jwk")],
                           check=True, env=env(*ES))
        n += 1
        up = n
        procs.append(subprocess.Popen(["socat", f"TCP-LISTEN:{up},bind=127.0.0.1,reuseaddr,fork,backlog=128",
                                       f"EXEC:{TANGD} {db}"], stderr=subprocess.DEVNULL))
        for m in MODES:
            n += 1
            port[c, m] = n
            procs.append(subprocess.Popen([sys.executable, str(HERE / "tang-hsm.py"), str(n),
                                           f"http://127.0.0.1:{up}", m]))
    time.sleep(2)
    for c in CURVES:
        adv[c] = json.loads(subprocess.check_output(["curl", "-sf", f"http://127.0.0.1:{port[c, 'pass']}/adv"]))


def tang(mode, crv="P-521"):
    return {"url": f"http://127.0.0.1:{port[crv, mode]}", "adv": adv[crv]}


def encrypt(who, pin, cfg, data):
    out, rc = run([f"clevis-encrypt-{pin}", json.dumps(cfg)] + (["-y"] if pin == "tang" else []), data, env(*who), 30)
    assert rc == 0, (who, pin)
    return out.strip()


def verdict(out, rc, want):
    if rc == "hangs":
        return "hangs"
    if out == want:
        return "ok" if rc == 0 else "right bytes, but reports failure"
    if not out:
        return "fails, no output"
    kind = "secret mixed with garbage" if want in out else "wrong bytes"
    return f"**{kind}, {'reports success' if rc == 0 else 'exit 1'}**"


def main():
    start_servers()
    pool = concurrent.futures.ThreadPoolExecutor(int(os.environ.get("JOBS", 2 * os.cpu_count())))
    rows = []

    def case(section, name, jwe, want, reps=1, timeout=12):
        def one(client):
            seen = {}
            for _ in range(reps):
                v = verdict(*run(["clevis", "decrypt"], jwe, env(*client), timeout), want)
                seen[v] = seen.get(v, 0) + 1
            return "; ".join(k + (f" ({n} of {reps})" if len(seen) > 1 else "") for k, n in sorted(seen.items()))
        rows.append((section, name, [pool.submit(one, c[1:]) for c in CLIENTS]))

    for alg, who in (("ECDH-ES", ES), ("ECDH-ES+A256KW", KW)):
        s = f"{alg} binding, text secret"
        for mode, name in (("pass", "right Y"), ("flip", "flipped Y"), ("even", "server rebuilds Y from X, 16 runs"),
                           ("junk", "unrelated point"), ("offcurve", "not a point"), ("notjson", "not JSON"),
                           ("http500", "HTTP 500"), ("hang", "never answers")):
            case(s, name, encrypt(who, "tang", tang(mode), TEXT), TEXT, 16 if mode == "even" else 1)
        s = f"{alg} binding, binary secret"
        for mode, name in (("pass", "right Y"), ("flip", "flipped Y")):
            case(s, name, encrypt(who, "tang", tang(mode), BIN), BIN)
        s = f"{alg} binding, other curves, flipped Y"
        for crv in CURVES[1:]:
            case(s, crv, encrypt(who, "tang", tang("flip", crv), TEXT), TEXT)
        s = f"{alg} binding, altered ciphertext"
        for mode, name in (("pass", "right Y"), ("flip", "flipped Y")):
            f = encrypt(who, "tang", tang(mode), TEXT).split(b".")
            f[3] = (b"B" if f[3][:1] != b"B" else b"C") + f[3][1:]
            case(s, name, b".".join(f), TEXT)
        ok, flip, down = tang("pass"), tang("flip"), tang("http500")
        s = f"sss over {alg} bindings, 6 runs each"
        for name, cfg in (("1 of: flipped, right", {"t": 1, "pins": {"tang": [flip, ok]}}),
                          ("2 of: flipped, right, down", {"t": 2, "pins": {"tang": [flip, ok, down]}}),
                          ("flipped and nested sss of flipped or down",
                           {"t": 2, "pins": {"tang": [flip], "sss": {"t": 1, "pins": {"tang": [flip, down]}}}})):
            case(s, name, encrypt(who, "sss", cfg, TEXT), TEXT, 6)

    out, last = [], None
    for section, name, cells in rows:
        if section != last:
            out += ["", f"### {section}", "", "| Case | " + " | ".join(c[0] for c in CLIENTS) + " |",
                    "|---" * (len(CLIENTS) + 1) + "|"]
            last = section
        out.append(f"| {name} | " + " | ".join(c.result() for c in cells) + " |")
    pathlib.Path(sys.argv[1]).write_text("\n".join(out).strip() + "\n")


try:
    main()
finally:
    for proc in procs:
        proc.kill()
