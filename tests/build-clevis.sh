#!/bin/bash -e

# Builds the jose and clevis pinned in zfsbootmenu/Makefile (the ones that go
# into the EFI), runs their own tests for the latchset/tang#159 changes, and
# installs them under DESTDIR/usr. Nothing is written outside DESTDIR (clevis
# would otherwise drop its dracut and initramfs-tools hooks into the system).
#
# Usage: tests/build-clevis.sh DESTDIR
# Then:  PATH="DESTDIR/usr/bin:${PATH}" LD_LIBRARY_PATH="DESTDIR/usr/lib"

DEST="${1:?usage: ${0} DESTDIR}"
DEST="$(mkdir -p "${DEST}" && cd "${DEST}" && pwd)"
ROOT="$(cd "$(dirname "${0}")/.." && pwd)"
SRC="$(mktemp -d)"
trap 'rm -Rf "${SRC}"' EXIT

make -C "${ROOT}/zfsbootmenu" src/jose.tar.gz src/clevis.tar.gz

for PKG in jose clevis
do
	mkdir -p "${SRC}/${PKG}"
	tar -xzf "${ROOT}/zfsbootmenu/src/${PKG}.tar.gz" --strip-components=1 -C "${SRC}/${PKG}"
done

meson setup "${SRC}/jose/build" "${SRC}/jose" --prefix=/usr --libdir=lib -Ddocs=disabled
meson compile -C "${SRC}/jose/build"
meson test -C "${SRC}/jose/build" --print-errorlogs jose-jwk-pub
meson install -C "${SRC}/jose/build" --destdir "${DEST}"

# Point pkg-config at the staged jose only (a sysroot would apply to every
# other dependency too).
mkdir -p "${SRC}/pkgconfig"
sed "s|^prefix=.*|prefix=${DEST}/usr|" "${DEST}/usr/lib/pkgconfig/jose.pc" > "${SRC}/pkgconfig/jose.pc"
export PKG_CONFIG_PATH="${SRC}/pkgconfig"
export PATH="${DEST}/usr/bin:${PATH}"
export LD_LIBRARY_PATH="${DEST}/usr/lib"

meson setup "${SRC}/clevis/build" "${SRC}/clevis" --prefix=/usr --libdir=lib -Duser=root -Dgroup=root
meson compile -C "${SRC}/clevis/build"
meson test -C "${SRC}/clevis/build" --print-errorlogs pin-tang pin-tang-flip pin-sss pin-null
meson install -C "${SRC}/clevis/build" --destdir "${DEST}"
