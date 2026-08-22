#!/bin/bash -e

function ::passphrase {
	while true
	do
		PASS="$(dialog --insecure --output-fd '2' --visit-items --passwordform 'Enter your "boot-pool" encryption passphrase.' '9' '70' '0' 'Passphrase:' '1' '10' '' '0' '30' '25' '50' 3>&2 2>&1 1>&3)"

		if [ -z "${PASS}" ]
		then
			dialog --clear --title 'Error' --msgbox 'Empty passphrases are not allowed.' '5' '60' 3>&2 2>&1 1>&3
			continue
		fi

		echo -n "${PASS}"
		break
	done
}

D='/run/zfs'
mkdir -m '0700' -p "${D}"

F="${D}/boot-pool.key"
[ -e "${F}" ] || ::passphrase > "${F}"
