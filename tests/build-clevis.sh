#!/bin/bash -e

# Builds the jose and clevis pinned in zfsbootmenu/Makefile (the ones that go
# into the EFI) and installs them under PREFIX.
#
# Usage: tests/build-clevis.sh PREFIX

PREFIX="${1:?usage: ${0} PREFIX}"
ROOT="$(cd "$(dirname "${0}")/.." && pwd)"
SRC="$(mktemp -d)"
trap 'rm -Rf "${SRC}"' EXIT

make -C "${ROOT}/zfsbootmenu" src/jose.tar.gz src/clevis.tar.gz

for PKG in jose clevis
do
	mkdir -p "${SRC}/${PKG}"
	tar -xzf "${ROOT}/zfsbootmenu/src/${PKG}.tar.gz" --strip-components=1 -C "${SRC}/${PKG}"
done

meson setup "${SRC}/jose/build" "${SRC}/jose" --prefix="${PREFIX}" --libdir=lib -Ddocs=disabled
meson compile -C "${SRC}/jose/build"
meson test -C "${SRC}/jose/build" --print-errorlogs jose-jwk-pub
meson install -C "${SRC}/jose/build"

export PKG_CONFIG_PATH="${PREFIX}/lib/pkgconfig"
export PATH="${PREFIX}/bin:${PATH}"
export LD_LIBRARY_PATH="${PREFIX}/lib"

meson setup "${SRC}/clevis/build" "${SRC}/clevis" --prefix="${PREFIX}" --libdir=lib -Duser=root -Dgroup=root
meson compile -C "${SRC}/clevis/build"
meson test -C "${SRC}/clevis/build" --print-errorlogs pin-tang pin-tang-flip pin-sss pin-null
meson install -C "${SRC}/clevis/build"
