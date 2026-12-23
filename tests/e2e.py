#!/usr/bin/env python3
"""End-to-end test: TrueNAS install, Clevis bind and Tang unlock in QEMU.

Follows the README with a real TrueNAS installer ISO:

1. Boot the ISO (UEFI, OVMF), open a shell, run make.sh (served from the
   host), install TrueNAS to a virtio disk with the installer's own code.
2. Boot the disk: ZFSBootMenu asks for the boot-pool passphrase. Open the
   recovery shell, `set_rw_pool boot-pool`, `clevis zfs bind` to a Tang
   server that returns Y flipped (an HSM-backed Tang, latchset/tang#159,
   which only the patched clevis can use), reboot.
3. Boot the disk: no prompt; ZFSBootMenu unlocks boot-pool through Tang,
   patches the TrueNAS initrd and kexecs it; TrueNAS must come up and serve
   its web UI.
4. Stop Tang and boot again: ZFSBootMenu falls back to the passphrase
   prompt, and TrueNAS comes up after it is typed.

The EFI under test must log to the serial console (ttyS0). Only the Python
standard library is used.
"""

import argparse
import hashlib
import http.server
import os
import codecs
import re
import socket
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
from functools import partial
from pathlib import Path

HERE = Path(__file__).resolve().parent
HOST = "10.0.2.2"  # the host, seen from QEMU's user network
HTTP_PORT, TANG_PORT, FLIP_PORT, WEB_PORT = 18000, 17500, 17502, 18080
PASS = "e2e boot-pool passphrase"
ADMIN = "e2e-admin-password"

PARTIAL = re.compile(r"\x1b(\[[0-9;?]*[ -/]*|[()]|\][^\x07]{0,256})?$")
ANSI = re.compile(r"\x1b\[[0-9;?]*[ -/]*[@-~]|\x1b[()][0-9A-Za-z]|\x1b[=>78DEHMc]|\x1b\][^\x07]*\x07|[\x00-\x08\x0b-\x1f\x7f]")


class Fail(Exception):
    pass


def log(msg):
    print(f"\n>>> [{time.strftime('%H:%M:%S')}] {msg}", flush=True)


class Console:
    """The VM's serial port, with expect-style matching on ANSI-free text."""

    def __init__(self, path, logfile):
        for _ in range(100):
            try:
                self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                self.sock.connect(str(path))
                break
            except OSError:
                time.sleep(0.1)
        else:
            raise Fail(f"cannot connect to {path}")
        self.raw = open(logfile, "ab")
        self.text = ""
        self.pos = 0
        self.lock = threading.Condition()
        self.closed = False
        # Escape codes and UTF-8 characters can be split across reads: decode
        # incrementally and hold back an unfinished escape code.
        self.decoder = codecs.getincrementaldecoder("utf-8")("replace")
        self.carry = ""
        threading.Thread(target=self._reader, daemon=True).start()

    def _reader(self):
        while True:
            try:
                data = self.sock.recv(65536)
            except OSError:
                data = b""
            if not data:
                with self.lock:
                    self.closed = True
                    self.lock.notify_all()
                return
            self.raw.write(data)
            self.raw.flush()
            chunk = self.carry + self.decoder.decode(data)
            self.carry = ""
            if part := PARTIAL.search(chunk):
                chunk, self.carry = chunk[:part.start()], part.group(0)
            if chunk.endswith("\r"):
                chunk, self.carry = chunk[:-1], "\r" + self.carry
            clean = ANSI.sub("", chunk.replace("\r\n", "\n").replace("\r", "\n"))
            sys.stdout.write(clean)
            sys.stdout.flush()
            with self.lock:
                self.text += clean
                self.lock.notify_all()

    def expect(self, patterns, timeout, fail=()):
        """Wait for one of patterns; return (index, match). Patterns in fail raise."""
        pats = [re.compile(p) for p in patterns]
        bad = [re.compile(p) for p in fail]
        end = time.time() + timeout
        with self.lock:
            while True:
                window = self.text[self.pos:]
                for b in bad:
                    if m := b.search(window):
                        raise Fail(f"unexpected console output: {m.group(0)!r}")
                hits = [(m.start(), i, m) for i, p in enumerate(pats) if (m := p.search(window))]
                if hits:
                    _, i, m = min(hits, key=lambda h: h[0])
                    self.pos += m.end()
                    return i, m
                if self.closed:
                    raise Fail(f"console closed while waiting for {patterns}")
                left = end - time.time()
                if left <= 0:
                    raise Fail(f"timed out after {timeout}s waiting for {patterns}")
                self.lock.wait(min(left, 1))

    def send(self, data, delay=0.05):
        for ch in data:
            self.sock.sendall(ch.encode())
            time.sleep(delay)

    def line(self, cmd):
        self.send(cmd + "\r", delay=0.01)

    def sh(self, cmd, timeout=120, ok=True):
        """Run cmd in the shell on the console and return its output."""
        tag = f"E2E{int(time.time() * 1000) % 10**9}"
        self.line(f"{cmd}; echo {tag}-RC=$?")
        _, m = self.expect([rf"{tag}-RC=(\d+)"], timeout)
        rc = int(m.group(1))
        if ok and rc != 0:
            raise Fail(f"command failed with {rc}: {cmd}")
        return rc


class VM:
    def __init__(self, args, name, extra):
        self.sock = args.work / f"{name}.sock"
        self.sock.unlink(missing_ok=True)
        cmd = [
            "qemu-system-x86_64",
            "-name", name,
            "-machine", "q35,accel=kvm",
            "-cpu", "host",
            "-smp", "4",
            "-m", "8192",
            "-drive", f"if=pflash,format=raw,readonly=on,file={args.ovmf_code}",
            "-drive", f"if=pflash,format=raw,file={args.work / 'OVMF_VARS.fd'}",
            "-drive", f"file={args.work / 'disk.qcow2'},if=none,id=boot,format=qcow2",
            "-device", "virtio-blk-pci,drive=boot,serial=E2EBOOT0",
            "-netdev", f"user,id=net0,hostfwd=tcp:127.0.0.1:{WEB_PORT}-:80",
            "-device", "virtio-net-pci,netdev=net0",
            "-serial", f"unix:{self.sock},server=on,wait=off",
            "-display", "none",
            "-monitor", "none",
            *extra,
        ]
        log(f"starting VM {name}")
        self.proc = subprocess.Popen(cmd)
        self.con = Console(self.sock, args.work / f"{name}.serial.log")

    def wait(self, timeout):
        try:
            self.proc.wait(timeout)
        except subprocess.TimeoutExpired:
            raise Fail("VM did not power off")

    def kill(self):
        if self.proc.poll() is None:
            self.proc.kill()
            self.proc.wait()


class Quiet(http.server.SimpleHTTPRequestHandler):
    def log_message(self, fmt, *a):
        sys.stderr.write("http: " + fmt % a + "\n")


def serve(directory):
    srv = http.server.ThreadingHTTPServer(("0.0.0.0", HTTP_PORT), partial(Quiet, directory=str(directory)))
    threading.Thread(target=srv.serve_forever, daemon=True).start()


def start_tang(args):
    db = args.work / "tang-db"
    if not db.exists():
        db.mkdir()
        subprocess.run([args.tangd_keygen, str(db)], check=True)
    return subprocess.Popen(["socat", f"TCP-LISTEN:{TANG_PORT},reuseaddr,fork", f"EXEC:{args.tangd} {db}"])


def start_flip(args):
    return subprocess.Popen(
        [sys.executable, str(HERE / "tang-flip.py"), str(FLIP_PORT), f"http://127.0.0.1:{TANG_PORT}"],
        stderr=open(args.work / "tang-flip.log", "a"),
    )


def wait_web(timeout):
    end = time.time() + timeout
    while time.time() < end:
        try:
            with urllib.request.urlopen(f"http://127.0.0.1:{WEB_PORT}/", timeout=10) as res:
                if res.status < 500:
                    log(f"TrueNAS web UI answered {res.status}")
                    return
        except urllib.error.HTTPError as e:
            if e.code < 500:
                log(f"TrueNAS web UI answered {e.code}")
                return
        except OSError:
            pass
        time.sleep(10)
    raise Fail("TrueNAS web UI did not come up")


def installer_shell(con):
    """From wherever the installer console is, get to a root shell prompt."""
    while True:
        i, _ = con.expect([r"Install/Upgrade", r"login:\s*$", r"[#$] $"], 900)
        if i == 0:
            time.sleep(2)
            con.send("2")  # dialog: the menu's tags are 1 to 4; 2 is Shell
            time.sleep(0.5)
            con.send("\r")
        elif i == 1:
            con.line("root")
        else:
            con.line("export PS1='# '")
            con.sh("true")
            return


def stage_install(args, efi_sum):
    log("stage 1: install TrueNAS from the ISO with make.sh")
    vm = VM(args, "install", [
        "-cdrom", str(args.iso),
        "-kernel", str(args.kernel),
        "-initrd", str(args.initrd),
        "-append", "boot=live toram=filesystem.squashfs console=tty0 console=ttyS0,115200n8",
    ])
    con = vm.con
    try:
        installer_shell(con)
        url = f"http://{HOST}:{HTTP_PORT}"
        con.line(
            f"export TRUENAS_CLEVIS_EFI_URL={url}/BOOTx64.EFI; "
            f". <(curl -L --doh-url 'https://1.1.1.1/dns-query' '{url}/make.sh')"
        )
        for prompt in (r"Enter the encryption passphrase for \"boot-pool\"", r"Confirm the encryption passphrase"):
            con.expect([prompt], 300)
            time.sleep(1)
            con.send(PASS + "\r")
        installer_shell(con)  # make.sh ends with `exec login -f root`

        con.sh("grep -q 'encryption=on' /usr/lib/python3/dist-packages/truenas_installer/install.py")
        con.sh("ls -l /usr/local/sbin/chroot /usr/local/sbin/grub-install /usr/local/sbin/update-grub")
        con.sh(f"grep -qx 'TRUENAS_CLEVIS_EFI_URL={url}/BOOTx64.EFI' /etc/environment")
        con.sh("[ -s /run/zfs/boot-pool.key ]")

        con.sh(f"curl -fsS {url}/e2e-install.py | python3 - vda '{ADMIN}'", timeout=3600)

        log("check the ESP and the boot pool")
        con.sh("mkdir -p /mnt/esp && mount /dev/vda2 /mnt/esp && sha256sum /mnt/esp/EFI/debian/grubx64.efi /mnt/esp/EFI/boot/bootx64.efi > /tmp/esp.sum; cat /tmp/esp.sum; umount /mnt/esp")
        con.sh(f"[ \"$(awk '{{print $1}}' /tmp/esp.sum | sort -u)\" = '{efi_sum}' ]")
        con.sh("zpool import -N -o readonly=on boot-pool")
        con.sh("zfs get -H -o name,property,value encryption,keyformat,keylocation,encryptionroot boot-pool")
        con.sh("[ \"$(zfs get -H -o value encryption boot-pool)\" != off ]")
        con.sh("[ \"$(zfs get -H -o value keylocation boot-pool)\" = file:///run/zfs/boot-pool.key ]")
        con.sh("zfs get -H -o name,property,value -s local -r org.zfsbootmenu:active,org.zfsbootmenu:kernel,org.zfsbootmenu:commandline boot-pool/ROOT")
        con.sh("zfs get -H -o value -s local -r org.zfsbootmenu:active boot-pool/ROOT | grep -qx on")
        con.sh("zpool export boot-pool")
        con.line("poweroff -f")
        vm.wait(120)
    finally:
        vm.kill()


def zbm_unlock_prompt(con, timeout, fail=()):
    con.expect([r"Enter the encryption passphrase for \"boot-pool\""], timeout, fail)
    time.sleep(1)
    con.send(PASS + "\r")


def stage_bind(args):
    log("stage 2: first boot, bind boot-pool to Tang from the ZFSBootMenu recovery shell")
    vm = VM(args, "bind", [])
    con = vm.con
    prompt = r"Enter the encryption passphrase for \"boot-pool\""
    try:
        # README steps 6 to 8: Esc during the countdown, the passphrase, then
        # Ctrl+R in the menu for the recovery shell.
        con.expect([r"ESCAPE\W*boot menu"], 600)
        time.sleep(1)
        con.send("\x1b")
        while True:
            i, _ = con.expect([prompt, r"recovery shell"], 300)
            if i == 0:
                time.sleep(1)
                con.send(PASS + "\r")
            else:
                time.sleep(2)
                con.send("\x12")
                break
        while True:
            i, _ = con.expect([prompt, r"[#$>] $"], 120)
            if i == 0:
                time.sleep(1)
                con.send(PASS + "\r")
            else:
                break
        con.line("export PS1='# '")
        con.sh("true")
        con.sh("set_rw_pool 'boot-pool'")
        con.sh("grep -q 'negate tmp' /usr/bin/clevis-decrypt-tang")  # patched clevis in the EFI
        cfg = f'{{"url":"http://{HOST}:{FLIP_PORT}"}}'
        con.line(f"clevis zfs bind -d 'boot-pool' tang '{cfg}' <<< '{PASS}'; echo BIND-RC=$?")
        i, m = con.expect([r"Do you wish to trust these keys\? \[ynYN\]", r"BIND-RC=(\d+)"], 120)
        if i == 0:
            time.sleep(1)
            con.send("y\r")
            _, m = con.expect([r"BIND-RC=(\d+)"], 120)
        if m.group(1) != "0":
            raise Fail("clevis zfs bind failed")
        con.sh("clevis zfs list", ok=False)
        # New bindings use the standard format. The EFI has no cut or awk.
        con.sh("J=$(zfs get -H -o value io.github.latchset.clevis:cur:slt_00_jwe_prt_00 boot-pool)")
        con.sh("jose b64 dec -i- <<< \"${J%%.*}\" | grep -q '\"alg\":\"ECDH-ES\"'")
        con.sh("zfs get -H -o value -s local io.github.latchset.clevis:cur:slts boot-pool | grep -qx 1")
        # Make TrueNAS log to the serial console too, so failures can be read.
        con.sh("for D in $(zfs get -H -o name -s local -r org.zfsbootmenu:active boot-pool/ROOT); do "
               "zfs set org.zfsbootmenu:commandline=\"$(zfs get -H -o value org.zfsbootmenu:commandline $D) console=ttyS0,115200n8\" $D; done")
        con.sh("zpool export -a", ok=False)
        con.line("reboot -f || echo b > /proc/sysrq-trigger")
        time.sleep(5)
    finally:
        vm.kill()


def stage_boot(args, name, tang_up):
    if tang_up:
        log(f"stage {name}: boot unattended, unlocked through Tang")
    else:
        log(f"stage {name}: boot with Tang down, falls back to the passphrase")
    flip_log = args.work / "tang-flip.log"
    before = flip_log.read_text().count("POST /rec/") if flip_log.exists() else 0
    vm = VM(args, f"boot-{name}", [])
    con = vm.con
    try:
        prompt = r"Enter the encryption passphrase for \"boot-pool\""
        if tang_up:
            con.expect([r"Patching .*initrd"], 900, fail=[prompt])
        else:
            zbm_unlock_prompt(con, 900)
            con.expect([r"Patching .*initrd"], 300)
        wait_web(1800)
        if tang_up:
            after = flip_log.read_text().count("POST /rec/")
            if after <= before:
                raise Fail("boot did not ask the Tang server for the key")
    finally:
        vm.kill()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--iso", type=Path, required=True)
    ap.add_argument("--kernel", type=Path, required=True)
    ap.add_argument("--initrd", type=Path, required=True)
    ap.add_argument("--efi", type=Path, required=True, help="BOOTx64.EFI to install (built with a serial console)")
    ap.add_argument("--make-sh", type=Path, required=True)
    ap.add_argument("--ovmf-code", type=Path, required=True)
    ap.add_argument("--ovmf-vars", type=Path, required=True)
    ap.add_argument("--tangd", default="/usr/libexec/tangd")
    ap.add_argument("--tangd-keygen", default="/usr/libexec/tangd-keygen")
    ap.add_argument("--work", type=Path, required=True)
    args = ap.parse_args()

    args.work.mkdir(parents=True, exist_ok=True)
    srv = args.work / "srv"
    srv.mkdir(exist_ok=True)
    for src, dst in ((args.efi, "BOOTx64.EFI"), (args.make_sh, "make.sh"), (HERE / "e2e-install.py", "e2e-install.py")):
        (srv / dst).write_bytes(src.read_bytes())
    efi_sum = hashlib.sha256(args.efi.read_bytes()).hexdigest()
    # grub-install checks the image against the SHA256SUMS next to it.
    (srv / "SHA256SUMS").write_text(f"{efi_sum}  BOOTx64.EFI\n")

    (args.work / "OVMF_VARS.fd").write_bytes(args.ovmf_vars.read_bytes())
    subprocess.run(["qemu-img", "create", "-f", "qcow2", str(args.work / "disk.qcow2"), "32G"], check=True)

    serve(srv)
    tang = start_tang(args)
    flip = start_flip(args)
    try:
        stage_install(args, efi_sum)
        stage_bind(args)
        stage_boot(args, "3", tang_up=True)
        flip.terminate()
        flip.wait()
        stage_boot(args, "4", tang_up=False)
    except Fail as e:
        log(f"FAIL: {e}")
        return 1
    finally:
        for p in (tang, flip):
            if p.poll() is None:
                p.terminate()
    log("PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
