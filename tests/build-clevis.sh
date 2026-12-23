#!/bin/bash -e

# Builds the clevis pinned in zfsbootmenu/Makefile (the one that goes into the
# EFI) against the system's jose, runs its pin tests, and installs it under
# DESTDIR/usr. Nothing is written outside DESTDIR (clevis would otherwise drop
# its dracut and initramfs-tools hooks into the system).
#
# Usage: tests/build-clevis.sh DESTDIR
# Then:  PATH="DESTDIR/usr/bin:${PATH}"

DEST="${1:?usage: ${0} DESTDIR}"
DEST="$(mkdir -p "${DEST}" && cd "${DEST}" && pwd)"
ROOT="$(cd "$(dirname "${0}")/.." && pwd)"
SRC="$(mktemp -d)"
trap 'rm -Rf "${SRC}"' EXIT

make -C "${ROOT}/zfsbootmenu" src/clevis.tar.gz
tar -xzf "${ROOT}/zfsbootmenu/src/clevis.tar.gz" --strip-components=1 -C "${SRC}"

meson setup "${SRC}/build" "${SRC}" --prefix=/usr --libdir=lib -Duser=root -Dgroup=root
meson compile -C "${SRC}/build"
meson test -C "${SRC}/build" --print-errorlogs pin-tang pin-tang-flipped-y pin-sss pin-null
meson install -C "${SRC}/build" --destdir "${DEST}"
