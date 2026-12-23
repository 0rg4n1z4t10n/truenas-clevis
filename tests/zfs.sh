#!/bin/bash -e

# Integration test for `clevis zfs` against real ZFS and real Tang servers.
#
# Needs root, ZFS, the patched clevis and any jose on PATH, tangd, socat and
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
PORT_S=17503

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

::step 'patched clevis and stock jose are in use'
if jose jwk pub --help 2>&1 | grep -q -- '--flip'; then ::fail 'patched jose on PATH: this must pass with a stock one'; fi
grep -q 'negate tmp' "$(command -v clevis-decrypt-tang)" || ::fail 'stock clevis-decrypt-tang on PATH'

# Prints the "alg" of the JWE in slot $1.
function ::alg {
	::prop "cur:slt_${1}_jwe_prt_00" | cut -d. -f1 | jose b64 dec -i- | jose fmt -j- -g alg -u-
}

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
[ "$(::alg 01)" = 'ECDH-ES' ] || ::fail "new binding uses $(::alg 01), which other clevis versions may not read"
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

::step 'review 2: bind refuses a key that does not unlock the pool (key loaded)'
if clevis zfs bind -d "${POOL}" tang "${TANG_A}" <<< 'typo-typo' 2>/dev/null; then ::fail 'bind accepted a wrong key'; fi
::lock
::step 'review 2: bind refuses a key that does not unlock the pool (key not loaded)'
if clevis zfs bind -d "${POOL}" tang "${TANG_A}" <<< 'typo-typo' 2>/dev/null; then ::fail 'bind accepted a wrong key'; fi
[ "$(::slots)" = '1' ] || ::fail "a refused bind changed the slots: $(::slots)"
::consistent
clevis zfs unlock -d "${POOL}"

::step 'bind refuses a dataset that is not an encryption root'
if clevis zfs bind -d "${POOL}/ROOT" tang "${TANG_A}" <<< "${PASS}" 2>/dev/null; then ::fail 'bind accepted a dataset that is not an encryption root'; fi

::step '-y binds without the trust prompt'
clevis zfs bind -d "${POOL}" -y tang "{\"url\":\"http://127.0.0.1:${PORT_B}\"}" < <(printf '%s' "${PASS}") > /dev/null
[ "$(::slots)" = '2' ] || ::fail "expected 2 slots, got $(::slots)"

# Writes slot SLT with PIN, CFG and JWE directly, the way an older bind or a
# hand edit could have left it.
function ::raw_slot {
	(
		. clevis-zfs-lib
		clevis::zfs::bak_dev "${POOL}"
		clevis::zfs::set_dev_cur_tag "${POOL}"
		if [ "${1}" = 'new' ]; then SLT="$(clevis::zfs::new_dev_slt "${POOL}")"; else SLT="${1}"; fi
		clevis::zfs::set_dev_slt_pin "${POOL}" "${SLT}" "${2}"
		clevis::zfs::set_dev_slt_cfg "${POOL}" "${SLT}" "${3}"
		clevis::zfs::set_dev_slt_jwe "${POOL}" "${SLT}" "${4}"
		clevis::zfs::set_dev_cur_gat "${POOL}"
	) || ::fail 'raw slot write failed'
}

::step 'bindings made with v0.0.6 (key wrapping) unlock through both servers'
sed 's/"alg":"ECDH-ES"/"alg":"ECDH-ES+A256KW"/' "$(command -v clevis-encrypt-tang)" > "${TMP}/encrypt-v0.0.6"
chmod +x "${TMP}/encrypt-v0.0.6"
for CFG in "${TANG_A}" "${TANG_F}"
do
	::raw_slot 01 tang "${CFG}" "$(printf '%s' "${PASS}" | "${TMP}/encrypt-v0.0.6" "${CFG}")"
	[ "$(::alg 01)" = 'ECDH-ES+A256KW' ] || ::fail "v0.0.6 slot uses $(::alg 01)"
	::lock
	clevis zfs unlock -d "${POOL}" -s 01
	::unlocked || ::fail 'a v0.0.6 binding does not unlock'
done

::step 'sss that needs a flipped server, a plain one and a nested sss'
NESTED="{\"t\":3,\"pins\":{\"tang\":[${TANG_F},${TANG_B}],\"sss\":{\"t\":1,\"pins\":{\"tang\":[${TANG_F}]}}}}"
::raw_slot 01 sss "${NESTED}" "$(printf '%s' "${PASS}" | clevis encrypt sss "${NESTED}")"
for _ in 1 2 3 4 5
do
	::lock
	clevis zfs unlock -d "${POOL}" -s 01
	::unlocked || ::fail 'nested sss does not unlock'
done

::step 'review 2: dump and unlock skip a slot whose key is wrong'
BAD="$(printf 'typo-typo' | clevis encrypt tang "${TANG_A}")"
GOOD="$(::prop cur:slt_00_jwe_prt_00)"
::raw_slot new tang "${TANG_A}" "${GOOD}"     # 02: a good copy of slot 00
::raw_slot 00 tang "${TANG_A}" "${BAD}"       # 00: decrypts, but to a wrong key
::raw_slot 01 tang "${TANG_A}" "${BAD}"       # 01: the same
rm -f "/run/zfs/${POOL}.key"
clevis zfs dump -d "${POOL}"
[ "$(cat "/run/zfs/${POOL}.key")" = "${PASS}" ] || ::fail 'dump kept a key that does not unlock the pool'
::lock
clevis zfs unlock -d "${POOL}"
::unlocked || ::fail 'unlock stopped at the slot with a wrong key'

::step 'review 15: the key file is 0600 in a 0700 directory'
[ "$(stat -c %a "/run/zfs/${POOL}.key")" = '600' ] || ::fail "key file mode $(stat -c %a "/run/zfs/${POOL}.key")"
[ "$(stat -c %a /run/zfs)" = '700' ] || ::fail "/run/zfs mode $(stat -c %a /run/zfs)"

::step 'review 3: a Tang server that never answers times out'
socat "TCP-LISTEN:${PORT_S},bind=127.0.0.1,reuseaddr,fork" 'EXEC:sleep 3600' &
PIDS+=("${!}")
sleep 1
SILENT="{\"url\":\"http://127.0.0.1:${PORT_S}\",\"adv\":\"${TMP}/adv-${PORT_A}.jws\"}"
::raw_slot 00 tang "${SILENT}" "$(printf '%s' "${PASS}" | clevis encrypt tang "${SILENT}")"
::raw_slot 01 tang "${SILENT}" "$(printf '%s' "${PASS}" | clevis encrypt tang "${SILENT}")"
::lock
START="${SECONDS}"
CLEVIS_ZFS_TIMEOUT=5 clevis zfs unlock -d "${POOL}"
[ "$((SECONDS - START))" -lt 40 ] || ::fail "unlock took $((SECONDS - START)) s with a silent server"
::unlocked || ::fail 'unlock did not reach the slot after the silent ones'
rm -f "/run/zfs/${POOL}.key"
START="${SECONDS}"
CLEVIS_ZFS_TIMEOUT=5 clevis zfs dump -d "${POOL}"
[ "$((SECONDS - START))" -lt 40 ] || ::fail "dump took $((SECONDS - START)) s with a silent server"

::step 'review 5: parts are at most 8191 characters'
for KEY in $(zfs get -H -o property -s local all "${POOL}" | grep -E 'clevis:cur:slt_.._(cfg|jwe)_prt_')
do
	VAL="$(zfs get -H -o value "${KEY}" "${POOL}")"
	[ "${#VAL}" -le 8191 ] || ::fail "${KEY} is ${#VAL} characters"
done
LONG="$(printf '%09000d' 0)"
( . clevis-zfs-lib; clevis::zfs::set_dev_slt_cfg "${POOL}" 'fe' "${LONG}" ) || ::fail 'a 9000-character value was not stored'
[ "$( . clevis-zfs-lib; clevis::zfs::get_dev_slt_cfg "${POOL}" 'fe')" = "${LONG}" ] || ::fail 'a 9000-character value did not read back'
[ "$(::prop cur:slt_fe_cfg_prts)" = '2' ] || ::fail '9000 characters were not split in 2 parts'
( . clevis-zfs-lib; clevis::zfs::set_dev_slt_cfg "${POOL}" 'fe' '' ) || ::fail 'could not clear the test value'

::step 'review 6: a failed zfs set makes the library call fail'
if ( . clevis-zfs-lib; clevis::zfs::set_dev_slt_cfg "${POOL}/does-not-exist" '00' 'x' ) 2>/dev/null; then ::fail 'set on a missing dataset reported success'; fi

::step 'review 7: an interrupted change is detected, worked around and repaired'
SLTS_BEFORE="$(::slots)"
zfs set io.github.latchset.clevis:dat:cur_tag=interrupted "${POOL}"
zfs set io.github.latchset.clevis:cur:slts=99 "${POOL}"
if clevis zfs bind -d "${POOL}" tang "${TANG_A}" <<< "${PASS}" 2>/dev/null; then ::fail 'bind ran on inconsistent metadata'; fi
if clevis zfs unbind -d "${POOL}" -s 00 2>/dev/null; then ::fail 'unbind ran on inconsistent metadata'; fi
::lock
CLEVIS_ZFS_TIMEOUT=5 clevis zfs unlock -d "${POOL}"   # reads the backup
::unlocked || ::fail 'unlock did not use the backup of inconsistent metadata'
clevis zfs repair -d "${POOL}"
::consistent
[ "$(::slots)" = "${SLTS_BEFORE}" ] || ::fail "repair restored $(::slots) slots, expected ${SLTS_BEFORE}"

::step 'review 18: invalid slots give a clear error'
for SLT in zz 1ff -1 ''
do
	set +e
	OUT="$(clevis zfs unbind -d "${POOL}" -s "${SLT}" 2>&1)"; RC="${?}"
	set -e
	[ "${RC}" -ne 0 ] || ::fail "unbind accepted slot '${SLT}'"
	! grep -q 'value too great\|syntax error' <<< "${OUT}" || ::fail "raw bash error for slot '${SLT}': ${OUT}"
done

::step 'review 2/14: the ZFSBootMenu passphrase hook asks until the passphrase is right'
mkdir -p "${TMP}/dialog"
cat > "${TMP}/dialog/dialog" << 'STUB'
#!/bin/bash
# Answers --passwordbox with the next line of $DIALOG_ANSWERS, on stderr as dialog does.
case " ${*} " in
	*' --passwordbox '*)
		N="$(cat "${DIALOG_ANSWERS}.n" 2>/dev/null || echo 0)"
		echo "$((N + 1))" > "${DIALOG_ANSWERS}.n"
		LINE="$(sed -n "$((N + 1))p" "${DIALOG_ANSWERS}")"
		[ -n "${LINE}" ] || exit 1
		printf '%s' "${LINE}" >&2
		;;
esac
STUB
chmod +x "${TMP}/dialog/dialog"
printf '%s\n' 'wrong passphrase' "${PASS}" > "${TMP}/answers"
rm -f "/run/zfs/${POOL}.key" "${TMP}/answers.n"
PATH="${TMP}/dialog:${PATH}" DIALOG_ANSWERS="${TMP}/answers" ZBM_ENCRYPTION_ROOT="${POOL}" \
	bash "${ROOT}/zfsbootmenu/hooks/load-key.d/20-ensure-encryption-root-key.sh"
[ "$(cat "/run/zfs/${POOL}.key")" = "${PASS}" ] || ::fail 'hook 20 wrote a wrong key'
[ "$(cat "${TMP}/answers.n")" = '2' ] || ::fail 'hook 20 did not ask again after a wrong passphrase'
[ "$(stat -c %a "/run/zfs/${POOL}.key")" = '600' ] || ::fail 'hook 20 key file is not 0600'
# A valid key file is kept without asking.
rm -f "${TMP}/answers.n"; : > "${TMP}/answers"
PATH="${TMP}/dialog:${PATH}" DIALOG_ANSWERS="${TMP}/answers" ZBM_ENCRYPTION_ROOT="${POOL}" \
	bash "${ROOT}/zfsbootmenu/hooks/load-key.d/20-ensure-encryption-root-key.sh"
[ ! -e "${TMP}/answers.n" ] || ::fail 'hook 20 asked although the key file was valid'
# A wrong key file is replaced.
printf 'typo-typo' > "/run/zfs/${POOL}.key"
printf '%s\n' "${PASS}" > "${TMP}/answers"
PATH="${TMP}/dialog:${PATH}" DIALOG_ANSWERS="${TMP}/answers" ZBM_ENCRYPTION_ROOT="${POOL}" \
	bash "${ROOT}/zfsbootmenu/hooks/load-key.d/20-ensure-encryption-root-key.sh"
[ "$(cat "/run/zfs/${POOL}.key")" = "${PASS}" ] || ::fail 'hook 20 kept a wrong key file'

::step 'the ZFSBootMenu clevis hook writes the key of the encryption root it is asked for'
rm -f "/run/zfs/${POOL}.key"
CLEVIS_ZFS_TIMEOUT=5 ZBM_ENCRYPTION_ROOT="${POOL}" bash "${ROOT}/zfsbootmenu/hooks/load-key.d/10-exec-clevis-zfs-dump.sh"
[ "$(cat "/run/zfs/${POOL}.key")" = "${PASS}" ] || ::fail 'hook 10 did not write the key'

echo
echo 'PASS'
