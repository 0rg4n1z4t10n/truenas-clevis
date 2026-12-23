#!/bin/bash -e

# Builds every client compared in ../0001-tang-159-flipped-y.md under $LAB
# (default: ./lab). Then: LAB=... python3 matrix.py results.md
#
# Needs git, meson, ninja, gcc, pkg-config, the headers of jansson, OpenSSL
# and zlib, and socat, curl, tangd and python3 to run the tests.

LAB="$(mkdir -p "${LAB:-lab}" && cd "${LAB:-lab}" && pwd)"
HERE="$(cd "$(dirname "${0}")" && pwd)"
ORG="${ORG:-https://github.com/0rg4n1z4t10n}"
mkdir -p "${LAB}/src" "${LAB}/bin"

[ -d "${LAB}/src/jose" ] || git clone -q "${ORG}/jose" "${LAB}/src/jose"
[ -d "${LAB}/src/clevis" ] || git clone -q "${ORG}/clevis" "${LAB}/src/clevis"

function ::jose {   # NAME REF [REF to take --flip from]
	local S="${LAB}/src/jose-${1}"
	git -C "${LAB}/src/jose" worktree add -f --detach "${S}" "${2}" > /dev/null 2>&1
	[ -z "${3}" ] || git -C "${LAB}/src/jose" diff "$(git -C "${LAB}/src/jose" merge-base v16 "${3}")" "${3}" -- \
		cmd/jwk/pub.c include/jose/openssl.h lib/libjose.map lib/openssl/jwk.c | git -C "${S}" apply
	meson setup "${S}/build" "${S}" --prefix="${LAB}/jose-${1}" --libdir=lib > /dev/null
	meson install -C "${S}/build" > /dev/null
	echo "jose ${1}"
}

function ::clevis {   # NAME REF
	local S="${LAB}/src/clevis-${1}" B="${LAB}/bin/${1}"
	git -C "${LAB}/src/clevis" worktree add -f --detach "${S}" "${2}" > /dev/null 2>&1
	PKG_CONFIG_PATH="${LAB}/jose-v14/lib/pkgconfig" meson setup "${S}/build" "${S}" -Duser=root -Dgroup=root > /dev/null
	ninja -C "${S}/build" src/pins/sss/clevis-encrypt-sss src/pins/sss/clevis-decrypt-sss > /dev/null
	mkdir -p "${B}"
	cp "${S}/src/clevis" "${S}/src/clevis-decrypt" "${S}"/src/pins/tang/clevis-{en,de}crypt-tang \
		"${S}"/build/src/pins/sss/clevis-{en,de}crypt-sss "${B}"
	echo "clevis ${1}"
}

::jose v13 v13
::jose v14 v14
::jose v16 v16
::jose poc b7722d008f505eee9216bdc278f9a61ca6df146a
::jose A 7b530be3e3c1a6f321e5e8f3184ad90858f28a05
::jose A16 v16 7b530be3e3c1a6f321e5e8f3184ad90858f28a05

::clevis stock v23
::clevis v26 v26
::clevis poc cd73b4356e40a997cd2c97bcc5973187775857a6
::clevis A 4a2a5f7205c426f508fef30b9a2a8b1515eae321
::clevis B d33363a7000cad5ff0349c608ffc77ff9a012c32

# B on top of clevis 26: the same patch, only on the decryption script.
cp -r "${LAB}/bin/v26" "${LAB}/bin/B26"
git -C "${LAB}/src/clevis" diff d33363a7000cad5ff0349c608ffc77ff9a012c32~2 d33363a7000cad5ff0349c608ffc77ff9a012c32 -- \
	src/pins/tang/clevis-decrypt-tang | patch -s "${LAB}/bin/B26/clevis-decrypt-tang"

# The snippet from the review, word for word, in place of the last lines.
cp -r "${LAB}/bin/B" "${LAB}/bin/review"
S="${LAB}/bin/review/clevis-decrypt-tang"
sed '/^rep="$(jose jwk pub -i- <<< "$rep")"$/,$d' "${LAB}/bin/stock/clevis-decrypt-tang" > "${S}"
cat "${HERE}/review-snippet.sh" >> "${S}"
