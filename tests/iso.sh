#!/bin/bash -e

# Downloads a TrueNAS installer ISO (cached), verifies it and unpacks what the
# tests need: the live kernel and initrd, the GRUB config and the installer's
# install.py from the live root filesystem.
#
# Usage: tests/iso.sh URL OUTDIR

URL="${1:?usage: ${0} URL OUTDIR}"
OUT="${2:?usage: ${0} URL OUTDIR}"
ISO="${OUT}/${URL##*/}"

mkdir -p "${OUT}"

if [ ! -s "${ISO}" ]
then
	curl -fL --retry 5 -o "${ISO}.part" "${URL}"
	mv "${ISO}.part" "${ISO}"
fi

curl -fsL --retry 5 -o "${ISO}.sha256" "${URL}.sha256"
SUM="$(grep -oE '[0-9a-f]{64}' "${ISO}.sha256" | head -n 1)"
echo "${SUM}  ${ISO}" | sha256sum -c -

X="${OUT}/iso"
rm -Rf "${X}"
mkdir -p "${X}"
bsdtar -xf "${ISO}" -C "${X}"
chmod -R u+w "${X}"

echo '--- ISO contents'
find "${X}" -maxdepth 2 | sort
echo '--- GRUB config'
find "${X}" -name 'grub.cfg' -print -exec cat {} \;

SQ="$(find "${X}" -name '*.squashfs' -size +100M | head -n 1)"
[ -n "${SQ}" ] || { echo 'no root squashfs in ISO' >&2; exit 1; }
echo "--- live root: ${SQ}"

R="${OUT}/root"
rm -Rf "${R}"
unsquashfs -q -n -d "${R}" "${SQ}" \
	'usr/lib/python3/dist-packages/truenas_installer/*' \
	'etc/os-release' 'etc/version' 'boot/*' 2>/dev/null || true
ls -la "${R}/usr/lib/python3/dist-packages/truenas_installer/install.py"
cat "${R}/etc/os-release" "${R}/etc/version" 2>/dev/null || true
