"""Runs inside the TrueNAS installer ISO's live system.

Calls the installer's own install() (the code the Install/Upgrade menu
calls once a disk is picked), after docs/make.sh has patched it, so the
boot pool is created encrypted and the GRUB wrappers drop BOOTx64.EFI into
the ESP. Only the menu clicks are skipped.

Usage: python3 - DISK ADMIN_PASSWORD < e2e-install.py
"""

import asyncio
import inspect
import sys

from truenas_installer import disks as tn_disks
from truenas_installer.install import install


async def call(fn, *args):
    res = fn(*args)
    return await res if inspect.isawaitable(res) else res


async def main():
    name, password = sys.argv[1], sys.argv[2]

    disks = await call(tn_disks.list_disks)
    print("disks:", [d.name for d in disks], flush=True)
    target = [d for d in disks if d.name == name]
    if not target:
        sys.exit(f"disk {name} not found")

    params = inspect.signature(install).parameters
    print("install", inspect.signature(install), flush=True)

    def callback(progress, message):
        print(f"[{progress:.2f}] {message}", flush=True)

    known = {
        "destination_disks": target,
        "disks": target,
        "wipe_disks": [],
        "set_pmbr": False,
        "authentication": {"username": "truenas_admin", "password": password},
        "authentication_method": {"username": "truenas_admin", "password": password},
        "post_install": None,
        "sql": None,
        "callback": callback,
    }
    missing = [p for p in params if p not in known and params[p].default is inspect.Parameter.empty]
    if missing:
        sys.exit(f"install() takes parameters this test does not know: {missing}")

    await install(**{p: known[p] for p in params if p in known})
    print("E2E-INSTALL-OK", flush=True)


asyncio.run(main())
