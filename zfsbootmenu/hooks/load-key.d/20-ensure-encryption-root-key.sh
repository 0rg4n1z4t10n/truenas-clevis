#!/bin/bash -e

function ::passphrase {
	while true
	do
		PASS="$(dialog --keep-tite --title 'TrueNAS-Clevis' --insecure --passwordbox '\nEnter the encryption passphrase for "'"${ZBM_ENCRYPTION_ROOT}"'":' '10' '70' 3>&2 2>&1 1>&3)"

		if [ -z "${PASS}" ]
		then
			dialog --keep-tite --title 'Error' --msgbox '\nThe encryption passphrase cannot be empty.' '7' '70' 3>&2 2>&1 1>&3
			continue
		fi

		echo -n "${PASS}"
		break
	done
}

D='/run/zfs'
mkdir -m '0700' -p "${D}"

F="${D}/${ZBM_ENCRYPTION_ROOT}.key"
[ -e "${F}" ] || ::passphrase > "${F}"
