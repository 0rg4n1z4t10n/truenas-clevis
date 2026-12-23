#!/bin/bash -e

# Tests zfsbootmenu/hooks/boot-sel.d/10-patch-initrd.sh and the kexec wrapper
# from early-setup.d/90-patch-kexec.sh on a TrueNAS-like initrd (early
# microcode cpio followed by a zstd-compressed main cpio), with a stub zfs.
#
# Needs cpio, zstd, gzip. Runs as any user (paths under a temp dir via
# unshare would need root, so /run/zbm and /run/zfs are used only if
# writable; otherwise run with sudo).

ROOT="$(cd "$(dirname "${0}")/.." && pwd)"
T="$(mktemp -d)"
trap 'rm -Rf "${T}" /run/zbm' EXIT

function ::fail {
	echo "FAIL: ${*}" >&2
	exit 1
}

function ::step {
	echo
	echo "=== ${*}"
}

# A stub zfs: encryptionroot of the BE is boot-pool, and the key is good only
# if it is "good-key".
mkdir -p "${T}/bin"
cat > "${T}/bin/zfs" << 'STUB'
#!/bin/bash
case "${1} ${2}" in
	'get -H')
		echo 'boot-pool'
		;;
	'load-key -n')
		[ "$(cat)" = 'good-key' ]
		;;
	*)
		exit 1
		;;
esac
STUB
chmod +x "${T}/bin/zfs"
export PATH="${T}/bin:${PATH}"

function ::mkinitrd {
	# Builds an initrd in $1: [early cpio] + compressed main cpio ($2: zstd|gzip|none).
	local OUT="${1}" COMP="${2}"
	local E="${T}/early" M="${T}/main"
	rm -Rf "${E}" "${M}"
	mkdir -p "${E}/kernel/x86/microcode" "${M}/scripts/local-bottom" "${M}/etc"
	head -c 1000 /dev/urandom > "${E}/kernel/x86/microcode/GenuineIntel.bin"
	printf '%s\n' '/scripts/local-bottom/zfs "$@"' '[ -e /conf/param.conf ] && . /conf/param.conf' > "${M}/scripts/local-bottom/ORDER"
	echo 'original' > "${M}/etc/marker"
	(cd "${E}" && find . -mindepth 1 | cpio -o -H newc --quiet) > "${OUT}"
	if [ "${COMP}" = 'zstd2' ]
	then
		# A second early archive, as TrueNAS has (one per CPU vendor).
		rm -Rf "${E}" && mkdir -p "${E}/kernel/x86/microcode"
		head -c 3000 /dev/urandom > "${E}/kernel/x86/microcode/AuthenticAMD.bin"
		(cd "${E}" && find . -mindepth 1 | cpio -o -H newc --quiet) >> "${OUT}"
		COMP=zstd
	fi
	case "${COMP}" in
		zstd) (cd "${M}" && find . -mindepth 1 | cpio -o -H newc --quiet | zstd -q -19) >> "${OUT}" ;;
		gzip) (cd "${M}" && find . -mindepth 1 | cpio -o -H newc --quiet | gzip -9) >> "${OUT}" ;;
		nomc) (cd "${M}" && find . -mindepth 1 | cpio -o -H newc --quiet | zstd -q) > "${OUT}" ;;
	esac
}

::step 'patch a TrueNAS-like initrd (microcode + zstd)'
mkdir -p "${T}/be/boot"
::mkinitrd "${T}/be/boot/initrd.img-6.12" zstd
mkdir -m 0700 -p /run/zfs
printf 'good-key' > /run/zfs/boot-pool.key
chmod 0600 /run/zfs/boot-pool.key

export ZBM_SELECTED_BE='boot-pool/ROOT/25.10'
export ZBM_SELECTED_MOUNTPOINT="${T}/be"
export ZBM_SELECTED_INITRAMFS='/boot/initrd.img-6.12'

bash "${ROOT}/zfsbootmenu/hooks/boot-sel.d/10-patch-initrd.sh"

OUT='/run/zbm/initrd.cpio'
[ -s "${OUT}" ] || ::fail 'no patched initrd'
[ "$(cat /run/zbm/initrd.src)" = "${T}/be/boot/initrd.img-6.12" ] || ::fail 'initrd.src does not name the source initrd'
[ "$(stat -c %a /run/zbm)" = '700' ] || ::fail '/run/zbm is not 0700'

ORIG="$(stat -c %s "${T}/be/boot/initrd.img-6.12")"
cmp -n "${ORIG}" "${OUT}" "${T}/be/boot/initrd.img-6.12" || ::fail 'original initrd (with microcode) not kept intact at the start'

# The appended archive starts at the next 4-byte boundary after the original.
APP="$(( (ORIG + 3) / 4 * 4 ))"
tail -c "+$((APP + 1))" "${OUT}" > "${T}/extra.cpio"
[ "$(head -c 6 "${T}/extra.cpio")" = '070701' ] || ::fail 'appended cpio not 4-byte aligned after the original'
mkdir -p "${T}/x"
(cd "${T}/x" && cpio -idv --quiet < "${T}/extra.cpio")
cpio -tv < "${T}/extra.cpio" > "${T}/extra.list"
cat "${T}/extra.list"

! grep -qE ' \.$' "${T}/extra.list" || ::fail 'appended cpio has a "." entry'
[ "$(cat "${T}/x/run/zfs/boot-pool.key")" = 'good-key' ] || ::fail 'key not in the appended cpio'
grep -qE '^-rw------- .* run/zfs/boot-pool.key$' "${T}/extra.list" || ::fail 'key is not 0600 in the cpio'
grep -qE '^drwx------ .* run/zfs$' "${T}/extra.list" || ::fail 'run/zfs is not 0700 in the cpio'
grep -q '^/scripts/local-bottom/zfs' "${T}/x/scripts/local-bottom/ORDER" || ::fail 'ORDER lost the original entries'
grep -q '^/scripts/local-bottom/patch-rootfs' "${T}/x/scripts/local-bottom/ORDER" || ::fail 'ORDER does not run patch-rootfs'
[ -x "${T}/x/scripts/local-bottom/patch-rootfs" ] || ::fail 'patch-rootfs missing'
[ -x "${T}/x/etc/zfs/initramfs-tools-load-key.d/10-rebind-runzfs.sh" ] || ::fail 'load-key hook missing'
sh -n "${T}/x/scripts/local-bottom/patch-rootfs" || ::fail 'patch-rootfs does not parse'
sh -n "${T}/x/scripts/local-bottom/patch-systemd-system-conf" || ::fail 'patch-systemd-system-conf does not parse'

::step 'patch-rootfs installs the wrappers and the grub.cfg watcher'
mkdir -p "${T}/newroot/etc/systemd"
sed "s|^MNT='/root'|MNT='${T}/newroot'|" "${T}/x/scripts/local-bottom/patch-rootfs" > "${T}/patch-rootfs"
sh "${T}/patch-rootfs"
for F in chroot grub-install update-grub truenas-clevis-sync
do
	cmp "${ROOT}/sbin/${F}" "${T}/newroot/root/.local/sbin/${F}" || ::fail "embedded ${F} differs from sbin/${F}"
done
[ -L "${T}/newroot/etc/systemd/system/multi-user.target.wants/truenas-clevis-sync.path" ] || ::fail 'path unit not enabled'
grep -qx 'PathChanged=/boot/grub/grub.cfg' "${T}/newroot/etc/systemd/system/truenas-clevis-sync.path" || ::fail 'path unit content'

::step 'kexec wrapper uses the patched initrd only for its source'
mkdir -p "${T}/zbm/bin"
sed "s|/zbm/bin/kexec|${T}/zbm/bin/kexec|" "${ROOT}/zfsbootmenu/hooks/early-setup.d/90-patch-kexec.sh" > "${T}/90-patch-kexec.sh"
bash "${T}/90-patch-kexec.sh"
sed -i "s|exec /usr/sbin/kexec|exec echo|" "${T}/zbm/bin/kexec"
GOT="$("${T}/zbm/bin/kexec" -l kernel "--initrd=${T}/be/boot/initrd.img-6.12" --command-line=x)"
[ "${GOT}" = "-l kernel --initrd=/run/zbm/initrd.cpio --command-line=x" ] || ::fail "kexec args: ${GOT}"
if "${T}/zbm/bin/kexec" -l kernel "--initrd=${T}/other/initrd" 2>/dev/null; then ::fail 'kexec accepted an initrd that was not patched'; fi

::step 'a wrong key stops the patch'
printf 'bad-key' > /run/zfs/boot-pool.key
if bash "${ROOT}/zfsbootmenu/hooks/boot-sel.d/10-patch-initrd.sh" 2>/dev/null; then ::fail 'patched with a wrong key'; fi
[ ! -e /run/zbm/initrd.cpio ] || ::fail 'stale patched initrd left behind'
[ ! -e /run/zbm/initrd.src ] || ::fail 'stale initrd.src left behind'
if "${T}/zbm/bin/kexec" -l kernel "--initrd=${T}/be/boot/initrd.img-6.12" 2>/dev/null; then ::fail 'kexec booted without a patched initrd'; fi
printf 'good-key' > /run/zfs/boot-pool.key

::step 'two early microcode archives before the main one (TrueNAS 25.10)'
::mkinitrd "${T}/be/boot/initrd.img-6.12" zstd2
bash "${ROOT}/zfsbootmenu/hooks/boot-sel.d/10-patch-initrd.sh"
[ -s /run/zbm/initrd.cpio ] || ::fail 'initrd with two early archives not patched'

::step 'gzip main archive'
::mkinitrd "${T}/be/boot/initrd.img-6.12" gzip
bash "${ROOT}/zfsbootmenu/hooks/boot-sel.d/10-patch-initrd.sh"
[ -s /run/zbm/initrd.cpio ] || ::fail 'gzip initrd not patched'

::step 'initrd without early microcode'
::mkinitrd "${T}/be/boot/initrd.img-6.12" nomc
bash "${ROOT}/zfsbootmenu/hooks/boot-sel.d/10-patch-initrd.sh"
[ -s /run/zbm/initrd.cpio ] || ::fail 'initrd without microcode not patched'

echo
echo PASS
