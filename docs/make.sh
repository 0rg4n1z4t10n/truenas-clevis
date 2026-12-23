#!/bin/bash -e

function ::passphrase {
	while true
	do
		PASS_0="$(dialog --keep-tite --title 'TrueNAS-Clevis' --insecure --passwordbox '\nEnter the encryption passphrase for "boot-pool":' '10' '70' 3>&2 2>&1 1>&3)"

		if [ -z "${PASS_0}" ]
		then
			dialog --keep-tite --title 'Error' --msgbox '\nThe encryption passphrase cannot be empty.' '7' '70' 3>&2 2>&1 1>&3
			continue
		fi

		PASS_1="$(dialog --keep-tite --title 'TrueNAS-Clevis' --insecure --passwordbox '\nConfirm the encryption passphrase for "boot-pool":' '10' '70' 3>&2 2>&1 1>&3)"

		if [ "${PASS_0}" != "${PASS_1}" ]
		then
			dialog --keep-tite --title 'Error' --msgbox '\nPassphrases do not match.' '7' '70' 3>&2 2>&1 1>&3
			continue
		fi

		echo -n "${PASS_1}"
		break
	done
}

D='/run/zfs'
mkdir -m '0700' -p "${D}"

F="${D}/boot-pool.key"
::passphrase > "${F}"

if [ ! -e '/run/truenas-clevis' ]
then
	touch '/run/truenas-clevis'
else
	exec login -f "${USER}"
fi

F='/usr/lib/python3/dist-packages/truenas_installer/install.py'
sed -Ei 's|"compatibility=grub2"|"compatibility=grub2",\n            "-o", "feature@encryption=enabled"|' "${F}"
sed -Ei 's|"-O", "devices=off"|"-O", "devices=off",\n            "-O", "encryption=on",\n            "-O", "keyformat=passphrase",\n            "-O", f"keylocation=file:///run/zfs/{BOOT_POOL}.key"|' "${F}"

D='/usr/local/sbin'
mkdir -p "${D}"

# --- EMBED

F="${D}/chroot"
echo -n 'IyEvYmluL2Jhc2ggLWUKCmNhc2UgIiR7Mn0iIGluCglncnViLWluc3RhbGwpCgkJLiBncnViLWluc3RhbGwKCQk7OwoJdXBkYXRlLWdydWIpCgkJLiB1cGRhdGUtZ3J1YgoJCTs7CgkqKQoJCWV4ZWMgL3Vzci9zYmluL2Nocm9vdCAiJHtAfSIKCQk7Owplc2FjCg==' | base64 -d > "${F}"
chmod +x "${F}"

F="${D}/grub-install"
echo -n 'IyEvYmluL2Jhc2ggLWUKCmlmIFsgIiR7MCMjKi99IiA9ICdjaHJvb3QnIF0KdGhlbgoJTU5UPSIkezF9IgpmaQoKZm9yIEFSRyBpbiAiJHtAfSIKZG8KCWNhc2UgIiR7QVJHfSIgaW4KCQktLWVmaS1kaXJlY3Rvcnk9KikKCQkJRUZJPSIke0FSRyMqPX0iCgkJCTs7CgkJLS10YXJnZXQ9KikKCQkJVEdUPSIke0FSRyMqPX0iCgkJCTs7CgkJLVw/fC1WfC0taGVscHwtLXVzYWdlfC0tdmVyc2lvbikKCQkJZXhlYyAiL3Vzci9zYmluLyR7MCMjKi99IiAiJHtAfSIKCQkJOzsKCWVzYWMKZG9uZQoKY2FzZSAiJHtUR1R9IiBpbgoJJycpCgkJIyBOT1AKCQk7OwoJaTM4Ni1wYykKCQlleGl0IDAKCQk7OwoJeDg2XzY0LWVmaSkKCQkjIE5PUAoJCTs7CgkqKQoJCWV4aXQgMQoJCTs7CmVzYWMKCm1rZGlyIC1wICIke01OVH0vJHtFRkk6LWJvb3QvZWZpfS9FRkkvZGViaWFuIgpjdXJsIC1mTG8gIiR7TU5UfS8ke0VGSTotYm9vdC9lZml9L0VGSS9kZWJpYW4vZ3J1Yng2NC5lZmkiIC0tZG9oLXVybCAiJHtUUlVFTkFTX0NMRVZJU19ET0hfVVJMOi1odHRwczovLzEuMS4xLjEvZG5zLXF1ZXJ5fSIgIiR7VFJVRU5BU19DTEVWSVNfRUZJX1VSTDotaHR0cHM6Ly9naXRodWIuY29tLzByZzRuMXo0dDEwbi90cnVlbmFzLWNsZXZpcy9yZWxlYXNlcy9sYXRlc3QvZG93bmxvYWQvQk9PVHg2NC5FRkl9Igo=' | base64 -d > "${F}"
chmod +x "${F}"

F="${D}/update-grub"
echo -n 'IyEvYmluL2Jhc2ggLWUKCmlmIFsgIiR7MCMjKi99IiA9ICdjaHJvb3QnIF0KdGhlbgoJTU5UPSIkezF9IgpmaQoKIi91c3Ivc2Jpbi8kezAjIyovfSIgIiR7QH0iCgpQT09MPSIkKGZpbmRtbnQgLW4gLW8gJ1NPVVJDRScgLU0gIiR7TU5UfS9ib290L2dydWIiKSIKUE9PTD0iJHtQT09MJSUvKn0iCgpST1dTPSIkKHpmcyBnZXQgLUggLW8gJ25hbWUsdmFsdWUnIC1zICdsb2NhbCcgJ3RydWVuYXM6a2VybmVsX3ZlcnNpb24nIDI+L2Rldi9udWxsKSIKUk9XUz0iJChhd2sgLXYgInJlPV4ke1BPT0x9LyIgJyQxIH4gcmUgeyBwcmludCAkMSAiOyIgJDI7IH07JyA8PDwgIiR7Uk9XU30iKSIKCmZvciBST1cgaW4gJHtST1dTfQpkbwoJS0RFVj0iJHtST1clJTsqfSIKCUtWRVI9IiR7Uk9XIyMqO30iCgoJUFJFRj0iJChhd2sgJ3sgZ3N1YigvWysuXS8sICJbJl0iKTsgcHJpbnQ7IH0nIDw8PCAiJHtLREVWLyR7UE9PTH19IikiCglTVUZGPSIkKGF3ayAneyBnc3ViKC9bKy5dLywgIlsmXSIpOyBwcmludDsgfScgPDw8ICIke0tWRVJ9IikiCglDTURTPSIkKGF3ayAtdiAicmU9XiR7UFJFRn1ALy4rLSR7U1VGRn0kIiAnJDEgPT0gImxpbnV4IiAmJiAkMiB+IHJlIHsgJDEgPSAiIjsgJDIgPSAiIjsgc3ViKCJeIiBGUyAiKyIsICIiKTsgcHJpbnQ7IH0nIDwgIiR7TU5UfS9ib290L2dydWIvZ3J1Yi5jZmciKSIKCgl6ZnMgc2V0ICdvcmcuemZzYm9vdG1lbnU6YWN0aXZlPW9uJyAiJHtLREVWfSIKCXpmcyBzZXQgIm9yZy56ZnNib290bWVudTpjb21tYW5kbGluZT0ke0NNRFN9IiAiJHtLREVWfSIKCXpmcyBzZXQgIm9yZy56ZnNib290bWVudTprZXJuZWw9JHtLVkVSfSIgIiR7S0RFVn0iCmRvbmUK' | base64 -d > "${F}"
chmod +x "${F}"

# ... EMBED

if [ -n "${TRUENAS_CLEVIS_DOH_URL}" ]
then
	echo "TRUENAS_CLEVIS_DOH_URL=${TRUENAS_CLEVIS_DOH_URL}" >> /etc/environment
fi

if [ -n "${TRUENAS_CLEVIS_EFI_URL}" ]
then
	echo "TRUENAS_CLEVIS_EFI_URL=${TRUENAS_CLEVIS_EFI_URL}" >> /etc/environment
fi

exec login -f "${USER}"
