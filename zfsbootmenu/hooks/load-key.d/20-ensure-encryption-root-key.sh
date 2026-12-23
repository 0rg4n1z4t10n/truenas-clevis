#!/bin/bash -e

# ZFSBootMenu runs this when it needs the key of ZBM_ENCRYPTION_ROOT and the
# clevis hook (10-*) did not provide it. Ask for the passphrase until it
# unlocks the encryption root, and write it where keylocation points
# (file:///run/zfs/<root>.key, / in <root> replaced by :), so that both
# ZFSBootMenu and the TrueNAS initramfs can load it.

umask 077

D='/run/zfs'
mkdir -p "${D}"
chmod 0700 "${D}"

F="${D}/${ZBM_ENCRYPTION_ROOT//\//:}.key"

function ::valid {
	zfs load-key -n -L 'prompt' "${ZBM_ENCRYPTION_ROOT}" < "${1}" > /dev/null 2>&1
}

if [ -s "${F}" ] && ::valid "${F}"
then
	exit 0
fi

rm -f "${F}"

while true
do
	PASS="$(dialog --keep-tite --title 'TrueNAS-Clevis' --insecure --passwordbox '\nEnter the encryption passphrase for "'"${ZBM_ENCRYPTION_ROOT}"'":' '10' '70' 3>&2 2>&1 1>&3)" || true

	if [ -z "${PASS}" ]
	then
		dialog --keep-tite --title 'Error' --msgbox '\nThe encryption passphrase cannot be empty.' '7' '70' 3>&2 2>&1 1>&3 || true
		continue
	fi

	printf '%s' "${PASS}" > "${F}.tmp"

	if ::valid "${F}.tmp"
	then
		mv -f "${F}.tmp" "${F}"
		exit 0
	fi

	rm -f "${F}.tmp"
	dialog --keep-tite --title 'Error' --msgbox '\nWrong passphrase.' '7' '70' 3>&2 2>&1 1>&3 || true
done
