#!/bin/bash -e

# Wrap kexec so that it loads the initrd patched by boot-sel.d/10-patch-initrd.sh
# in place of the original. The patched initrd is used only for the initrd it
# was made from; any other --initrd is refused, so a failed or stale patch
# stops the boot in ZFSBootMenu instead of booting an initrd without the key.

KEXEC='/zbm/bin/kexec'

cat << 'EOS' > "${KEXEC}"
#!/bin/bash -e

INITRD='/run/zbm/initrd.cpio'
SRC='/run/zbm/initrd.src'

for ARG in "${@}"
do
	case "${ARG}" in
		--initrd=*)
			if [ ! -s "${INITRD}" ] || [ ! -s "${SRC}" ] || [ "${ARG#--initrd=}" != "$(cat "${SRC}")" ]
			then
				echo "truenas-clevis: no patched initrd for ${ARG#--initrd=}; not booting it" 1>&2
				exit 1
			fi
			set -- "${@}" "--initrd=${INITRD}"
			;;
		*)
			set -- "${@}" "${ARG}"
			;;
	esac

	shift
done

exec /usr/sbin/kexec "${@}"
EOS

chmod +x "${KEXEC}"
