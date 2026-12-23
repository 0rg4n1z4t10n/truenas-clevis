#!/bin/bash -e

# Tests docs/make.sh the way the README runs it (sourced in the installer's
# shell), in throwaway containers: review findings 10 (passphrase length and
# `echo -n`), 11 (stop if the installer edit does not apply) and 12 (refuse
# BIOS boots). Needs docker.

ROOT="$(cd "$(dirname "${0}")/.." && pwd)"
T="$(mktemp -d)"
trap 'rm -Rf "${T}"' EXIT
IMAGE="${IMAGE:-ubuntu:24.04}"

function ::fail {
	echo "FAIL: ${*}" >&2
	exit 1
}

function ::step {
	echo
	echo "=== ${*}"
}

mkdir -p "${T}/stubs"
cat > "${T}/stubs/dialog" << 'STUB'
#!/bin/bash
# --passwordbox answers with the next line of /answers (on stderr, as dialog does).
case " ${*} " in
	*' --passwordbox '*)
		N="$(cat /tmp/answers.n 2>/dev/null || echo 0)"
		echo "$((N + 1))" > /tmp/answers.n
		LINE="$(sed -n "$((N + 1))p" /answers)"
		[ -n "${LINE}" ] || { echo 'dialog: out of answers' >&2; exit 1; }
		printf '%s' "${LINE}" >&2
		;;
	*' --msgbox '*)
		echo "dialog msgbox: ${*}" >> /tmp/msgbox.log
		;;
esac
STUB
cat > "${T}/stubs/login" << 'STUB'
#!/bin/bash
echo "login ${*}" > /tmp/login.log
STUB
chmod +x "${T}/stubs/"*

# ::run NAME INSTALL_PY EFI(yes|no) ANSWERS... -- runs make.sh; leaves results in $T/NAME
function ::run {
	local NAME="${1}" PY="${2}" EFI="${3}"
	shift 3
	mkdir -p "${T}/${NAME}"
	printf '%s\n' "${@}" > "${T}/${NAME}/answers"
	local -a MOUNTS=(-v "${ROOT}:/src:ro" -v "${T}/stubs:/stubs:ro" -v "${T}/${NAME}:/out" -v "${T}/${NAME}/answers:/answers:ro" -v "${PY}:/fixture.py:ro")
	# /sys/firmware is replaced by an empty tmpfs; with EFI=yes, efi/ is made
	# in it (mounting needs --privileged).
	docker run --rm --privileged "${MOUNTS[@]}" -e "FAKE_EFI=${EFI}" -e TRUENAS_CLEVIS_EFI_URL=http://example.invalid/BOOTx64.EFI "${IMAGE}" bash -c '
		export PATH="/stubs:${PATH}" USER=root
		mount -t tmpfs tmpfs /sys/firmware
		[ "${FAKE_EFI}" != yes ] || mkdir -p /sys/firmware/efi
		F=/usr/lib/python3/dist-packages/truenas_installer/install.py
		mkdir -p "${F%/*}"
		cp /fixture.py "${F}"
		cd /tmp
		. /src/docs/make.sh
		echo "$?" > /out/rc
		' > "${T}/${NAME}/log" 2>&1 || true
	# Collect what make.sh changed (from a second look is impossible: the
	# container is gone), so the inner script copies results before exiting.
}

# The inner script above cannot copy results after `exec login`, so do the
# copy in the login stub instead.
cat > "${T}/stubs/login" << 'STUB'
#!/bin/bash
echo "login ${*}" > /out/login
cp /usr/lib/python3/dist-packages/truenas_installer/install.py /out/install.py
cp -a /usr/local/sbin /out/sbin
cp /etc/environment /out/environment 2>/dev/null || true
cp /run/zfs/boot-pool.key /out/key 2>/dev/null || true
stat -c %a /run/zfs/boot-pool.key > /out/key.mode 2>/dev/null || true
stat -c %a /run/zfs > /out/dir.mode 2>/dev/null || true
cp /tmp/answers.n /out/answers.n 2>/dev/null || true
STUB
chmod +x "${T}/stubs/login"

PASS='correct horse battery staple'

::step 'UEFI boot, supported installer: patches it, installs the wrappers, keeps the key'
::run ok "${ROOT}/tests/fixtures/install.py" yes 'short' "${PASS}" 'mismatch-mismatch' "${PASS}" "${PASS}"
cat "${T}/ok/log"
[ -e "${T}/ok/login" ] || ::fail 'make.sh did not finish (no login)'
grep -q '"-o", "feature@encryption=enabled"' "${T}/ok/install.py" || ::fail 'install.py not patched'
"${ROOT}/tests/installer-patch.sh" "${ROOT}/tests/fixtures/install.py" > /dev/null || ::fail 'installer-patch check failed on the fixture'
for F in chroot grub-install update-grub truenas-clevis-sync
do
	cmp "${ROOT}/sbin/${F}" "${T}/ok/sbin/${F}" || ::fail "installed ${F} differs from sbin/${F}"
	[ -x "${T}/ok/sbin/${F}" ] || ::fail "${F} not executable"
done
[ "$(cat "${T}/ok/key")" = "${PASS}" ] || ::fail 'key file content'
[ "$(cat "${T}/ok/key.mode")" = '600' ] || ::fail "key file mode $(cat "${T}/ok/key.mode")"
[ "$(cat "${T}/ok/dir.mode")" = '700' ] || ::fail "/run/zfs mode $(cat "${T}/ok/dir.mode")"
[ "$(cat "${T}/ok/answers.n")" = '5' ] || ::fail "expected 5 prompts (short, then a mismatch), got $(cat "${T}/ok/answers.n")"
grep -qx 'TRUENAS_CLEVIS_EFI_URL=http://example.invalid/BOOTx64.EFI' "${T}/ok/environment" || ::fail 'EFI URL not passed to the installer'

::step 'a passphrase made of echo options is kept as typed'
::run echo "${ROOT}/tests/fixtures/install.py" yes '-neeeeee' '-neeeeee'
[ "$(cat "${T}/echo/key")" = '-neeeeee' ] || ::fail "key file holds '$(cat "${T}/echo/key")'"

::step 'an installer the edit does not match: stops, nothing installed'
sed 's/"devices=off"/"devices=on"/' "${ROOT}/tests/fixtures/install.py" > "${T}/unsupported.py"
::run unsupported "${T}/unsupported.py" yes "${PASS}" "${PASS}"
cat "${T}/unsupported/log"
[ ! -e "${T}/unsupported/login" ] || ::fail 'make.sh went on with an unsupported installer'
[ "$(cat "${T}/unsupported/rc")" != '0' ] || ::fail 'make.sh returned 0 for an unsupported installer'
grep -q 'not supported' "${T}/unsupported/log" || ::fail 'no error message'

::step 'BIOS boot: refused before anything is changed'
::run bios "${ROOT}/tests/fixtures/install.py" no "${PASS}" "${PASS}"
cat "${T}/bios/log"
[ ! -e "${T}/bios/login" ] || ::fail 'make.sh went on in BIOS mode'
[ "$(cat "${T}/bios/rc")" != '0' ] || ::fail 'make.sh returned 0 in BIOS mode'
grep -q 'UEFI' "${T}/bios/log" || ::fail 'no error message'

echo
echo PASS
