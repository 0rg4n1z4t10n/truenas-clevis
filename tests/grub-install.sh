#!/bin/bash -e

# Tests sbin/grub-install and the chroot wrapper's ESP backup (review
# finding 1): the ZFSBootMenu image is downloaded and verified before it
# replaces anything, and when the download or the check fails the previous
# image is put back, so an update never leaves the ESP empty or holding an
# error page.
#
# Needs python3 and curl; the ESP backup part needs root (loop device, vfat)
# and is skipped otherwise.

ROOT="$(cd "$(dirname "${0}")/.." && pwd)"
T="$(mktemp -d)"
PIDS=()
PORT=18999

function ::cleanup {
	for PID in "${PIDS[@]}"; do kill "${PID}" 2>/dev/null || true; done
	if [ -n "${LOOP}" ]; then umount "${T}/esp" 2>/dev/null || true; losetup -d "${LOOP}" 2>/dev/null || true; fi
	rm -Rf "${T}"
}
trap ::cleanup EXIT

function ::fail {
	echo "FAIL: ${*}" >&2
	exit 1
}

function ::step {
	echo
	echo "=== ${*}"
}

# A fake release: BOOTx64.EFI v1 and v2 (PE files start with MZ), SHA256SUMS.
mkdir -p "${T}/www/v1" "${T}/www/v2" "${T}/www/bad" "${T}/www/html"
{ printf 'MZ'; head -c 4096 /dev/urandom; } > "${T}/www/v1/BOOTx64.EFI"
{ printf 'MZ'; head -c 4096 /dev/urandom; } > "${T}/www/v2/BOOTx64.EFI"
for V in v1 v2; do (cd "${T}/www/${V}" && sha256sum BOOTx64.EFI > SHA256SUMS); done
cp "${T}/www/v2/BOOTx64.EFI" "${T}/www/bad/BOOTx64.EFI"
(cd "${T}/www/v1" && sha256sum BOOTx64.EFI) > "${T}/www/bad/SHA256SUMS"   # wrong sum
echo '<html>404</html>' > "${T}/www/html/BOOTx64.EFI"
(cd "${T}/www/html" && sha256sum BOOTx64.EFI > SHA256SUMS)              # right sum, not a PE

python3 -m http.server "${PORT}" --bind 127.0.0.1 --directory "${T}/www" > /dev/null 2>&1 &
PIDS+=("${!}")
for _ in $(seq 50); do curl -sf "http://127.0.0.1:${PORT}/v1/SHA256SUMS" > /dev/null && break; sleep 0.1; done

# grub-install is run as the installer runs it: `chroot ROOT grub-install
# ...`, through the chroot wrapper, with ROOT holding /boot/efi and /data.
mkdir -p "${T}/bin"
for F in chroot grub-install update-grub truenas-clevis-sync
do
	ln -s "${ROOT}/sbin/${F}" "${T}/bin/${F}"
done
export PATH="${T}/bin:${PATH}"

R="${T}/root"
mkdir -p "${R}/boot/efi" "${R}/data"
ESP="${R}/boot/efi/EFI/debian/grubx64.efi"

function ::install {
	# ::install DIR [extra env...]
	local DIR="${1}"
	shift
	env -u TRUENAS_CLEVIS_EFI_SHA256 TRUENAS_CLEVIS_DOH_URL=none \
		TRUENAS_CLEVIS_EFI_URL="http://127.0.0.1:${PORT}/${DIR}/BOOTx64.EFI" "${@}" \
		chroot "${R}" grub-install --target=x86_64-efi --efi-directory=/boot/efi --bootloader-id=debian --recheck --no-floppy --no-nvram
}

::step 'BIOS target is a no-op, --version passes through'
chroot "${R}" grub-install --target=i386-pc /dev/null
[ ! -e "${ESP}" ] || ::fail 'i386-pc wrote an EFI image'

::step 'fresh install downloads, verifies and keeps a copy and the settings'
::install v1
cmp "${ESP}" "${T}/www/v1/BOOTx64.EFI" || ::fail 'v1 not installed'
cmp "${R}/data/subsystems/truenas-clevis/BOOTx64.EFI" "${T}/www/v1/BOOTx64.EFI" || ::fail 'no copy kept in /data'
grep -qx "TRUENAS_CLEVIS_EFI_URL=http://127.0.0.1:${PORT}/v1/BOOTx64.EFI" "${R}/data/subsystems/truenas-clevis/config" || ::fail 'settings not kept'
[ ! -e "${R}/boot/efi/EFI/debian/.grubx64.efi.tmp" ] || ::fail 'temporary file left on the ESP'

::step 'a 404 keeps the previous image'
::install missing 2>/dev/null
cmp "${ESP}" "${T}/www/v1/BOOTx64.EFI" || ::fail 'a failed download changed the ESP'

grep -qx "TRUENAS_CLEVIS_EFI_URL=http://127.0.0.1:${PORT}/v1/BOOTx64.EFI" "${R}/data/subsystems/truenas-clevis/config" || ::fail 'a failed download changed the saved settings'

::step 'a wrong checksum keeps the previous image'
::install bad 2>/dev/null
cmp "${ESP}" "${T}/www/v1/BOOTx64.EFI" || ::fail 'an image with a wrong checksum was installed'

::step 'an error page is never installed'
::install html 2>/dev/null
cmp "${ESP}" "${T}/www/v1/BOOTx64.EFI" || ::fail 'an HTML page was installed'

::step 'an emptied ESP (as after mkdosfs) is refilled from /data when the download fails'
rm -Rf "${R}/boot/efi/EFI"
::install missing 2>/dev/null
cmp "${ESP}" "${T}/www/v1/BOOTx64.EFI" || ::fail 'ESP left empty'

::step 'the saved settings are used by later updates'
rm -f "${ESP}"
env -u TRUENAS_CLEVIS_EFI_URL TRUENAS_CLEVIS_DOH_URL=none \
	chroot "${R}" grub-install --target=x86_64-efi --efi-directory=/boot/efi
cmp "${ESP}" "${T}/www/v1/BOOTx64.EFI" || ::fail 'settings from /data were not used'

::step 'an explicit SHA-256 is enforced'
::install v2 TRUENAS_CLEVIS_EFI_SHA256="$(sha256sum < "${T}/www/v1/BOOTx64.EFI" | cut -d' ' -f1)" 2>/dev/null
cmp "${ESP}" "${T}/www/v1/BOOTx64.EFI" || ::fail 'image with a different SHA-256 installed'
::install v2 TRUENAS_CLEVIS_EFI_SHA256="$(sha256sum < "${T}/www/v2/BOOTx64.EFI" | cut -d' ' -f1)"
cmp "${ESP}" "${T}/www/v2/BOOTx64.EFI" || ::fail 'v2 not installed with its SHA-256'

::step 'nothing to fall back to: fails and leaves the ESP alone'
rm -Rf "${R}/data/subsystems" "${R}/boot/efi/EFI"
mkdir -p "${R}/boot/efi/EFI/debian"
if ::install missing 2>/dev/null; then ::fail 'succeeded with no image'; fi
[ ! -e "${ESP}" ] || ::fail 'something was written to the ESP'

modprobe vfat 2>/dev/null || true
if [ "$(id -u)" -eq 0 ] && command -v mkfs.vfat > /dev/null && grep -qw vfat /proc/filesystems
then
	::step 'the chroot wrapper saves the ESP image before mkdosfs formats it'
	truncate -s 64M "${T}/esp.img"
	LOOP="$(losetup -f --show "${T}/esp.img")"
	mkfs.vfat "${LOOP}" > /dev/null
	mkdir -p "${T}/esp"
	mount "${LOOP}" "${T}/esp"
	mkdir -p "${T}/esp/EFI/debian"
	cp "${T}/www/v2/BOOTx64.EFI" "${T}/esp/EFI/debian/grubx64.efi"
	umount "${T}/esp"
	rm -f /run/truenas-clevis/grubx64.efi.prev
	# `chroot ROOT mkdosfs -F 32 -s 1 -n EFI PART`, with a stub chroot that formats for real.
	mkdir -p "${T}/sbin-stub"
	cat > "${T}/sbin-stub/chroot" << 'STUB'
#!/bin/bash
shift
exec "${@}"
STUB
	chmod +x "${T}/sbin-stub/chroot"
	sed "s|/usr/sbin/chroot|${T}/sbin-stub/chroot|g" "${ROOT}/sbin/chroot" > "${T}/chroot-test"
	chmod +x "${T}/chroot-test"
	(cd "${T}" && ./chroot-test "${R}" mkdosfs -F 32 -s 1 -n EFI "${LOOP}" > /dev/null)
	cmp /run/truenas-clevis/grubx64.efi.prev "${T}/www/v2/BOOTx64.EFI" || ::fail 'ESP image not saved before mkdosfs'
	mount "${LOOP}" "${T}/esp"
	[ ! -e "${T}/esp/EFI/debian/grubx64.efi" ] || ::fail 'mkdosfs did not run'
	umount "${T}/esp"

	::step 'and grub-install puts it back when the download fails'
	rm -Rf "${R}/boot/efi/EFI"
	::install missing 2>/dev/null
	cmp "${ESP}" "${T}/www/v2/BOOTx64.EFI" || ::fail 'saved ESP image not reinstalled'
	rm -f /run/truenas-clevis/grubx64.efi.prev
else
	echo 'skipping the ESP backup test (needs root, mkfs.vfat and vfat support)'
fi

echo
echo PASS
