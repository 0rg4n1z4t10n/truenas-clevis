#!/bin/bash -e

# Integration test for `clevis zfs` against real ZFS and real Tang servers.
#
# Needs root, ZFS, the patched jose and clevis on PATH, tangd, socat and
# python3. Starts its own servers on 127.0.0.1:
#   TANG_A  plain Tang
#   TANG_B  plain Tang (second key set, used for sss)
#   TANG_F  TANG_A behind tang-flip.py (returns Y flipped, like an HSM)
#
# Usage: sudo tests/zfs.sh

ROOT="$(cd "$(dirname "${0}")/.." && pwd)"
TMP="$(mktemp -d)"
POOL="clevis-test-$$"
PASS='correct horse battery staple'
PIDS=()

PORT_A=17500
PORT_B=17501
PORT_F=17502

function ::cleanup {
	set +e
	zpool destroy -f "${POOL}" 2>/dev/null
	for PID in "${PIDS[@]}"
	do
		kill "${PID}" 2>/dev/null
	done
	rm -Rf "${TMP}" "/run/zfs/${POOL}.key"
}
trap ::cleanup EXIT

function ::step {
	echo
	echo "=== ${*}"
}

function ::fail {
	echo "FAIL: ${*}" >&2
	exit 1
}

function ::tang {
	local PORT="${1}"
	local DB="${TMP}/db-${PORT}"

	mkdir -p "${DB}"
	"${TANGD_KEYGEN}" "${DB}"
	socat "TCP-LISTEN:${PORT},bind=127.0.0.1,reuseaddr,fork" "EXEC:${TANGD} ${DB}" &
	PIDS+=("${!}")
}

function ::wait_http {
	local I
	for (( I=0; I<50; I++ ))
	do
		curl -sf "http://127.0.0.1:${1}/adv" > /dev/null && return 0
		sleep 0.2
	done
	::fail "server on port ${1} did not come up"
}

function ::lock {
	zfs unmount "${POOL}" 2>/dev/null || true
	zfs unload-key "${POOL}"
	[ "$(zfs get -H -o value keystatus "${POOL}")" = 'unavailable' ] || ::fail 'key still loaded'
}

function ::unlocked {
	[ "$(zfs get -H -o value keystatus "${POOL}")" = 'available' ]
}

function ::prop {
	zfs get -H -o value -s local "io.github.latchset.clevis:${1}" "${POOL}" 2>/dev/null | awk '!/^-$/' || true
}

function ::slots {
	zfs get -H -o value -s local io.github.latchset.clevis:cur:slts "${POOL}" 2>/dev/null | awk '!/^-?$/' || true
}

function ::consistent {
	local TAG GAT
	TAG="$(::prop dat:cur_tag)"
	GAT="$(::prop dat:cur_gat)"
	[ -n "${TAG}" ] && [ "${TAG}" = "${GAT}" ] || ::fail "metadata tag ${TAG} != gat ${GAT}"
}

TANGD="${TANGD:-$(command -v tangd || echo /usr/libexec/tangd)}"
TANGD_KEYGEN="${TANGD_KEYGEN:-$(command -v tangd-keygen || echo /usr/libexec/tangd-keygen)}"

# Use the clevis-zfs scripts from this checkout.
mkdir -p "${TMP}/bin"
for F in "${ROOT}"/clevis/zfs/*
do
	ln -s "${F}" "${TMP}/bin/clevis-zfs-${F##*/}"
done
export PATH="${TMP}/bin:${PATH}"

::step 'patched jose and clevis are in use'
jose jwk pub --help 2>&1 | grep -q -- '--flip' || ::fail 'jose has no --flip (stock jose on PATH?)'
grep -q -- '--flip' "$(command -v clevis-decrypt-tang)" || ::fail 'stock clevis-decrypt-tang on PATH'

::step 'start Tang servers'
::tang "${PORT_A}"
::tang "${PORT_B}"
::wait_http "${PORT_A}"
::wait_http "${PORT_B}"
python3 "${ROOT}/tests/tang-flip.py" "${PORT_F}" "http://127.0.0.1:${PORT_A}" 2> "${TMP}/flip.log" &
PIDS+=("${!}")
::wait_http "${PORT_F}"

TANG_A="{\"url\":\"http://127.0.0.1:${PORT_A}\"}"
TANG_F="{\"url\":\"http://127.0.0.1:${PORT_F}\"}"

# Trust the advertisements up front so encrypt does not prompt.
for PORT in "${PORT_A}" "${PORT_B}" "${PORT_F}"
do
	curl -sf "http://127.0.0.1:${PORT}/adv" > "${TMP}/adv-${PORT}.jws"
done
TANG_A="{\"url\":\"http://127.0.0.1:${PORT_A}\",\"adv\":\"${TMP}/adv-${PORT_A}.jws\"}"
TANG_B="{\"url\":\"http://127.0.0.1:${PORT_B}\",\"adv\":\"${TMP}/adv-${PORT_B}.jws\"}"
TANG_F="{\"url\":\"http://127.0.0.1:${PORT_F}\",\"adv\":\"${TMP}/adv-${PORT_F}.jws\"}"

::step 'create an encrypted pool the way the patched TrueNAS installer does'
truncate -s 256M "${TMP}/disk"
mkdir -m 0700 -p /run/zfs
echo -n "${PASS}" > "/run/zfs/${POOL}.key"
zpool create -f \
	-o compatibility=grub2 \
	-o feature@encryption=enabled \
	-O devices=off \
	-O encryption=on \
	-O keyformat=passphrase \
	-O "keylocation=file:///run/zfs/${POOL}.key" \
	-O mountpoint=none \
	"${POOL}" "${TMP}/disk"
zfs create "${POOL}/ROOT"
rm -f "/run/zfs/${POOL}.key"
[ "$(zfs get -H -o value encryptionroot "${POOL}/ROOT")" = "${POOL}" ] || ::fail 'unexpected encryption root'

::step 'usage errors exit 2'
set +e
clevis zfs bind 2>/dev/null; [ "${?}" -eq 2 ] || ::fail 'bind without -d'
clevis zfs bind -d "${POOL}" tang 2>/dev/null <<< "${PASS}"; [ "${?}" -eq 2 ] || ::fail 'bind without CFG'
clevis zfs unbind -d "${POOL}" 2>/dev/null; [ "${?}" -eq 2 ] || ::fail 'unbind without -s'
set -e

::step 'bind slot 00 to a plain Tang server (README form: key on stdin with <<<)'
clevis zfs bind -d "${POOL}" tang "${TANG_A}" <<< "${PASS}"
[ "$(::slots)" = '1' ] || ::fail "expected 1 slot, got $(::slots)"
::consistent
clevis zfs list -d "${POOL}"
clevis zfs list | grep -q "^${POOL} *00 *tang" || ::fail 'list does not show slot 00'

::step 'unlock with slot 00'
::lock
clevis zfs unlock -d "${POOL}"
::unlocked || ::fail 'unlock did not load the key'

::step 'dump writes the key file the boot loader and initramfs read'
clevis zfs dump -d "${POOL}"
[ -s "/run/zfs/${POOL}.key" ] || ::fail 'no key file'
::lock
zfs load-key "${POOL}"   # keylocation=file:///run/zfs/<pool>.key, as in TrueNAS
::unlocked || ::fail 'key file from dump does not load'
rm -f "/run/zfs/${POOL}.key"

::step 'bind slot 01 through a server that flips Y (HSM-backed Tang)'
clevis zfs bind -d "${POOL}" tang "${TANG_F}" <<< "${PASS}"
[ "$(::slots)" = '2' ] || ::fail "expected 2 slots, got $(::slots)"
grep -q 'ECDH-ES+A256KW' <(::prop cur:slt_01_jwe_prt_00 | cut -d. -f1 | jose b64 dec -i-) \
	|| ::fail 'new binding does not use key wrapping'
::lock
clevis zfs unlock -d "${POOL}" -s 01
::unlocked || ::fail 'unlock through the flipping server failed'
grep -q 'POST /rec/' "${TMP}/flip.log" || ::fail 'flipping server was not used'

::step 'unlock fails cleanly when no slot can be decrypted'
kill "${PIDS[0]}"   # TANG_A down: slot 00 fails, and so does 01 (proxy to A)
::lock
if clevis zfs unlock -d "${POOL}" 2>/dev/null; then ::fail 'unlock succeeded with all servers down'; fi
! ::unlocked || ::fail 'key loaded with all servers down'

::step 'restart Tang A with the same keys'
socat "TCP-LISTEN:${PORT_A},bind=127.0.0.1,reuseaddr,fork" "EXEC:${TANGD} ${TMP}/db-${PORT_A}" &
PIDS[0]="${!}"
::wait_http "${PORT_A}"
clevis zfs unlock -d "${POOL}"
::unlocked || ::fail 'unlock after restart failed'

::step 'bind an sss slot large enough to need several property parts'
SSS="{\"t\":1,\"pins\":{\"tang\":[${TANG_B},${TANG_B},${TANG_B},${TANG_B},${TANG_B},${TANG_B},${TANG_B},${TANG_B},${TANG_B},${TANG_B},${TANG_B},${TANG_F}]}}"
SSS="$(jose fmt -j "${SSS}" -o-)"
# Inline the advertisements so the config itself is > 8192 bytes.
ADV_B="$(jose fmt -j- -Oo- < "${TMP}/adv-${PORT_B}.jws")"
ADV_F="$(jose fmt -j- -Oo- < "${TMP}/adv-${PORT_F}.jws")"
SSS="${SSS//\"adv\":\"${TMP}\/adv-${PORT_B}.jws\"/\"adv\":${ADV_B}}"
SSS="${SSS//\"adv\":\"${TMP}\/adv-${PORT_F}.jws\"/\"adv\":${ADV_F}}"
[ "${#SSS}" -gt 8192 ] || ::fail "sss config only ${#SSS} bytes"
printf '%s' "${PASS}" | clevis zfs bind -d "${POOL}" sss "${SSS}"
[ "$(::slots)" = '3' ] || ::fail "expected 3 slots, got $(::slots)"
[ "$(::prop cur:slt_02_cfg_prts)" -ge 2 ] || ::fail 'cfg not split'
[ "$(::prop cur:slt_02_jwe_prts)" -ge 2 ] || ::fail 'jwe not split'
CFG="$(clevis zfs list -d "${POOL}" | awk '$2 == "02" { print $4 }')"
[ "${CFG}" = "${SSS}" ] || ::fail 'cfg read back differs'
::lock
clevis zfs unlock -d "${POOL}" -s 02
::unlocked || ::fail 'unlock with the sss slot failed'
::consistent

::step 'slots that cannot be decrypted fall through to the next one'
kill "${PIDS[0]}"   # TANG_A down: slots 00 and 01 fail, sss slot 02 still has B
::lock
clevis zfs unlock -d "${POOL}"
::unlocked || ::fail 'unlock did not fall through to slot 02'
socat "TCP-LISTEN:${PORT_A},bind=127.0.0.1,reuseaddr,fork" "EXEC:${TANGD} ${TMP}/db-${PORT_A}" &
PIDS[0]="${!}"
::wait_http "${PORT_A}"

::step 'unbind slot 00 shifts the later slots down'
clevis zfs unbind -d "${POOL}" -s 00
[ "$(::slots)" = '2' ] || ::fail "expected 2 slots, got $(::slots)"
[ "$(::prop cur:slt_00_pin)" = 'tang' ] || ::fail 'slot 00 pin after shift'
[ "$(::prop cur:slt_01_pin)" = 'sss' ] || ::fail 'slot 01 pin after shift'
[ -z "$(::prop cur:slt_02_pin)" ] || ::fail 'slot 02 left behind'
[ -z "$(::prop cur:slt_02_jwe_prts)" ] || ::fail 'slot 02 jwe left behind'
::consistent
::lock
clevis zfs unlock -d "${POOL}" -s 01
::unlocked || ::fail 'unlock with shifted sss slot failed'

::step 'unbind the last slot'
clevis zfs unbind -d "${POOL}" -s 01
clevis zfs unbind -d "${POOL}" -s 00
[ "$(::slots)" = '0' ] || ::fail "expected 0 slots, got $(::slots)"
if clevis zfs unbind -d "${POOL}" -s 00 2>/dev/null; then ::fail 'unbind of a missing slot succeeded'; fi
[ -z "$(zfs get -H -o property -s local all "${POOL}" | grep 'clevis:cur:slt_')" ] || ::fail 'slot properties left behind'

::step 'rebind with -s overwrites a slot in place'
clevis zfs bind -d "${POOL}" tang "${TANG_A}" <<< "${PASS}"
clevis zfs bind -d "${POOL}" -s 00 tang "${TANG_F}" <<< "${PASS}"
[ "$(::slots)" = '1' ] || ::fail "expected 1 slot, got $(::slots)"
clevis zfs list -d "${POOL}" | grep -q "${PORT_F}" || ::fail 'slot 00 not overwritten'
::lock
clevis zfs unlock -d "${POOL}"
::unlocked || ::fail 'unlock after overwrite failed'

echo
echo 'PASS'
