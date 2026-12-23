#!/bin/bash -e

# ZFSBootMenu runs this after a boot environment is picked and before it
# kexecs its kernel. TrueNAS's initramfs loads boot-pool's key from
# keylocation=file:///run/zfs/boot-pool.key, which only exists in
# ZFSBootMenu's memory, so append a small cpio archive to the BE's initrd
# with:
#
#   - that key file (only the key of the BE's encryption root), plus an
#     initramfs-tools load-key hook that exposes it at /run/zfs;
#   - local-bottom scripts that install the grub-install/update-grub
#     wrappers into the new root and put them first on systemd's PATH.
#
# The original initrd (early microcode included) is kept as is; the kernel
# unpacks the appended archive after it, and its files replace earlier ones.
# The result is /run/zbm/initrd.cpio, and /run/zbm/initrd.src names the
# initrd it was made from, so the kexec wrapper only uses it for that one.

umask 077

echo $'Patching \033[1;33m'"${ZBM_SELECTED_INITRAMFS}"$'\033[0m for \033[0;36m'"${ZBM_SELECTED_BE}"$'\033[0m ...' 1>&2

RUNZBM='/run/zbm'
mkdir -p "${RUNZBM}"
chmod 0700 "${RUNZBM}"

OUT="${RUNZBM}/initrd.cpio"
SRC="${RUNZBM}/initrd.src"
rm -f "${OUT}" "${OUT}.tmp" "${SRC}"

INITRD="${ZBM_SELECTED_MOUNTPOINT}${ZBM_SELECTED_INITRAMFS}"
[ -s "${INITRD}" ] || { echo "No initrd at ${INITRD}" 1>&2; exit 1; }

# Offset of the main (compressed) archive: after the early uncompressed cpio
# archives (CPU microcode, one per vendor), if there are any.
function ::byte {
	dd if="${INITRD}" bs=1 skip="${1}" count="${2}" status=none | od -An -tx1 | tr -d ' \n'
}

OFF=0
while [ "$(::byte "${OFF}" 6)" = '303730373031' ]
do
	BLOCKS="$(tail -c "+$((OFF + 1))" "${INITRD}" | cpio -t 2>&1 >/dev/null | awk '$2 == "blocks" { print $1; }')"
	[ -n "${BLOCKS}" ] && [ "${BLOCKS}" -gt 0 ] || { echo "Cannot size the early cpio at ${OFF} in ${INITRD}" 1>&2; exit 1; }
	OFF="$((OFF + BLOCKS * 512))"
	# Skip the zero padding between the archives.
	while [ "$(::byte "${OFF}" 1)" = '00' ]
	do
		OFF="$((OFF + 1))"
	done
done

MAGIC="$(::byte "${OFF}" 4)"
case "${MAGIC}" in
	28b52ffd)
		DECOMP='zstd -dcq'
		;;
	1f8b*)
		DECOMP='gzip -dc'
		;;
	*)
		echo "Unsupported initrd compression (${MAGIC}) in ${INITRD}" 1>&2
		exit 1
		;;
esac

TMP="$(mktemp -d)"
trap 'rm -Rf "${TMP}"' EXIT
cd "${TMP}"

D='scripts/local-bottom'
mkdir -p "${D}"
chmod 0755 scripts "${D}"

# The ORDER file of the initrd, with our scripts added at the end.
F="${D}/ORDER"
# shellcheck disable=SC2086
tail -c "+$((OFF + 1))" "${INITRD}" | ${DECOMP} | cpio -i --quiet --to-stdout "${F}" > "${F}"
[ -s "${F}" ] || { echo "No ${F} in ${INITRD}" 1>&2; exit 1; }
cat << EOF >> "${F}"
/scripts/local-bottom/patch-rootfs "\$@"
[ -e /conf/param.conf ] && . /conf/param.conf
/scripts/local-bottom/patch-systemd-system-conf "\$@"
[ -e /conf/param.conf ] && . /conf/param.conf
EOF
chmod 0644 "${F}"

D='etc/zfs/initramfs-tools-load-key.d'
mkdir -p "${D}"
chmod 0755 etc etc/zfs "${D}"

F="${D}/10-rebind-runzfs.sh"
cat << EOF > "${F}"
#!/bin/sh
set -e

mkdir -p '/run/zfs'
chmod 0700 '/run/zfs'
mount --move '/run' '/tmp'
mount --bind '/run/zfs' '/tmp/zfs'
mount --move '/tmp' '/run'
EOF
chmod 0755 "${F}"

# The key of the BE's encryption root, if it is encrypted.
ROOT="$(zfs get -H -o value encryptionroot "${ZBM_SELECTED_BE}")"
if [ -n "${ROOT}" ] && [ "${ROOT}" != '-' ]
then
	KEY="/run/zfs/${ROOT//\//:}.key"

	if ! zfs load-key -n -L 'prompt' "${ROOT}" < "${KEY}" > /dev/null 2>&1
	then
		echo "The key in ${KEY} does not unlock ${ROOT}" 1>&2
		exit 1
	fi

	mkdir -p run/zfs
	chmod 0755 run
	chmod 0700 run/zfs
	cp "${KEY}" "run/zfs/${KEY##*/}"
	chmod 0600 "run/zfs/${KEY##*/}"
fi

D='scripts/local-bottom'

F="${D}/patch-rootfs"
cat << EOF > "${F}"
#!/bin/sh
set -e

MNT='/root'

D="\${MNT}/root/.local/sbin"
mkdir -p "\${D}"

# --- EMBED

F="\${D}/chroot"
echo -n 'IyEvYmluL2Jhc2ggLWUKCiMgSW50ZXJjZXB0cyBgY2hyb290IFJPT1QgQ01EIC4uLmAgZnJvbSB0aGUgVHJ1ZU5BUyBpbnN0YWxsZXIgYW5kIHVwZGF0ZXIuCgpjYXNlICIkezJ9IiBpbgoJZ3J1Yi1pbnN0YWxsKQoJCS4gZ3J1Yi1pbnN0YWxsCgkJOzsKCXVwZGF0ZS1ncnViKQoJCS4gdXBkYXRlLWdydWIKCQk7OwoJbWtkb3Nmc3xta2ZzLnZmYXR8bWtmcy5mYXQpCgkJIyBUaGUgdXBkYXRlciByZWZvcm1hdHMgdGhlIEVTUCBiZWZvcmUgaXQgcmVpbnN0YWxscyB0aGUgYm9vdCBsb2FkZXIuCgkJIyBTYXZlIHRoZSBpbWFnZSB0aGF0IGlzIHRoZXJlIG5vdywgc28gZ3J1Yi1pbnN0YWxsIGNhbiBmYWxsIGJhY2sgdG8KCQkjIGl0IGlmIHRoZSBuZXcgb25lIGNhbm5vdCBiZSBkb3dubG9hZGVkLgoJCVBBUlQ9IiR7KjogLTF9IgoJCWlmIFsgLWIgIiR7UEFSVH0iIF0KCQl0aGVuCgkJCU09IiQobWt0ZW1wIC1kKSIKCQkJaWYgbW91bnQgLW8gcm8gLXQgdmZhdCAiJHtQQVJUfSIgIiR7TX0iIDI+L2Rldi9udWxsCgkJCXRoZW4KCQkJCWlmIFsgLXMgIiR7TX0vRUZJL2RlYmlhbi9ncnVieDY0LmVmaSIgXQoJCQkJdGhlbgoJCQkJCW1rZGlyIC1wICcvcnVuL3RydWVuYXMtY2xldmlzJwoJCQkJCWNwICIke019L0VGSS9kZWJpYW4vZ3J1Yng2NC5lZmkiICcvcnVuL3RydWVuYXMtY2xldmlzL2dydWJ4NjQuZWZpLnByZXYnCgkJCQlmaQoJCQkJdW1vdW50ICIke019IgoJCQlmaQoJCQlybWRpciAiJHtNfSIKCQlmaQoJCWV4ZWMgL3Vzci9zYmluL2Nocm9vdCAiJHtAfSIKCQk7OwoJKikKCQlleGVjIC91c3Ivc2Jpbi9jaHJvb3QgIiR7QH0iCgkJOzsKZXNhYwo=' | base64 -d > "\${F}"
chmod +x "\${F}"

F="\${D}/grub-install"
echo -n 'IyEvYmluL2Jhc2ggLWUKCiMgUmVwbGFjZXMgZ3J1Yi1pbnN0YWxsIGZvciB0aGUgVHJ1ZU5BUyBpbnN0YWxsZXIgYW5kIHVwZGF0ZXIgKHRocm91Z2ggdGhlCiMgY2hyb290IHdyYXBwZXIpLiBJbnN0ZWFkIG9mIEdSVUIsIGl0IHB1dHMgdGhlIHRydWVuYXMtY2xldmlzIFpGU0Jvb3RNZW51CiMgaW1hZ2UgYXQgRUZJL2RlYmlhbi9ncnVieDY0LmVmaTsgdGhlIGluc3RhbGxlciB0aGVuIGNvcGllcyBpdCB0bwojIEVGSS9ib290L2Jvb3R4NjQuZWZpLgojCiMgVGhlIGltYWdlIGlzIGRvd25sb2FkZWQgZnJvbSB0aGUgcmVsZWFzZSB0aGlzIHNjcmlwdCB3YXMgYnVpbHQgZm9yCiMgKFRSVUVOQVNfQ0xFVklTX1ZFUlNJT04sIHNldCB3aGVuIGEgcmVsZWFzZSBpcyBtYWRlKSBhbmQgY2hlY2tlZCBhZ2FpbnN0CiMgdGhhdCByZWxlYXNlJ3MgU0hBMjU2U1VNUyBiZWZvcmUgaXQgcmVwbGFjZXMgYW55dGhpbmcuIElmIHRoZSBkb3dubG9hZCBvcgojIHRoZSBjaGVjayBmYWlscywgdGhlIGxhc3QgaW1hZ2UgdGhhdCB3YXMgaW5zdGFsbGVkIGlzIHVzZWQgaW5zdGVhZCAoc2F2ZWQKIyBpbiAvZGF0YS9zdWJzeXN0ZW1zL3RydWVuYXMtY2xldmlzLCBhbmQgYnkgdGhlIGNocm9vdCB3cmFwcGVyIGp1c3QgYmVmb3JlCiMgdGhlIHVwZGF0ZXIgZm9ybWF0cyB0aGUgRVNQKSwgc28gYW4gdXBkYXRlIG5ldmVyIGxlYXZlcyB0aGUgRVNQIGVtcHR5LgojCiMgU2V0dGluZ3MsIGZyb20gdGhlIGVudmlyb25tZW50IG9yIGZyb20KIyAvZGF0YS9zdWJzeXN0ZW1zL3RydWVuYXMtY2xldmlzL2NvbmZpZyAoS0VZPVZBTFVFIGxpbmVzLCBrZXB0IGFjcm9zcwojIFRydWVOQVMgdXBncmFkZXMpOgojICAgVFJVRU5BU19DTEVWSVNfVkVSU0lPTiAgICAgcmVsZWFzZSB0YWcgdG8gaW5zdGFsbCwgb3IgImxhdGVzdCIKIyAgIFRSVUVOQVNfQ0xFVklTX0VGSV9VUkwgICAgIFVSTCBvZiBCT09UeDY0LkVGSSAob3ZlcnJpZGVzIHRoZSB2ZXJzaW9uKQojICAgVFJVRU5BU19DTEVWSVNfRUZJX1NIQTI1NiAgZXhwZWN0ZWQgU0hBLTI1NiBvZiB0aGF0IGZpbGUgKGVsc2UgdGhlCiMgICAgICAgICAgICAgICAgICAgICAgICAgICAgICBTSEEyNTZTVU1TIG5leHQgdG8gaXQgaXMgdXNlZCkKIyAgIFRSVUVOQVNfQ0xFVklTX0RPSF9VUkwgICAgIEROUy1vdmVyLUhUVFBTIHJlc29sdmVyLCBvciAibm9uZSIKCmlmIFsgIiR7MCMjKi99IiA9ICdjaHJvb3QnIF0KdGhlbgoJTU5UPSIkezF9IgpmaQoKZm9yIEFSRyBpbiAiJHtAfSIKZG8KCWNhc2UgIiR7QVJHfSIgaW4KCQktLWVmaS1kaXJlY3Rvcnk9KikKCQkJRUZJPSIke0FSRyMqPX0iCgkJCTs7CgkJLS10YXJnZXQ9KikKCQkJVEdUPSIke0FSRyMqPX0iCgkJCTs7CgkJLVw/fC1WfC0taGVscHwtLXVzYWdlfC0tdmVyc2lvbikKCQkJZXhlYyAiL3Vzci9zYmluLyR7MCMjKi99IiAiJHtAfSIKCQkJOzsKCWVzYWMKZG9uZQoKY2FzZSAiJHtUR1R9IiBpbgoJJycpCgkJIyBOT1AKCQk7OwoJaTM4Ni1wYykKCQkjIFpGU0Jvb3RNZW51IGlzIEVGSSBvbmx5OyBtYWtlLnNoIHJlZnVzZXMgQklPUyBpbnN0YWxscy4KCQlleGl0IDAKCQk7OwoJeDg2XzY0LWVmaSkKCQkjIE5PUAoJCTs7CgkqKQoJCWV4aXQgMQoJCTs7CmVzYWMKClJFUE89J2h0dHBzOi8vZ2l0aHViLmNvbS8wcmc0bjF6NHQxMG4vdHJ1ZW5hcy1jbGV2aXMnCkRFRkFVTFRfVkVSU0lPTj0nbGF0ZXN0JwoKREFUQT0nL2RhdGEvc3Vic3lzdGVtcy90cnVlbmFzLWNsZXZpcycKCmZvciBGIGluICIke0RBVEF9L2NvbmZpZyIgIiR7TU5UfSR7REFUQX0vY29uZmlnIgpkbwoJaWYgWyAtciAiJHtGfSIgXQoJdGhlbgoJCXdoaWxlIElGUz0nPScgcmVhZCAtciBLRVkgVkFMCgkJZG8KCQkJY2FzZSAiJHtLRVl9IiBpbgoJCQkJVFJVRU5BU19DTEVWSVNfVkVSU0lPTnxUUlVFTkFTX0NMRVZJU19FRklfVVJMfFRSVUVOQVNfQ0xFVklTX0VGSV9TSEEyNTZ8VFJVRU5BU19DTEVWSVNfRE9IX1VSTCkKCQkJCQlbIC1uICIkeyFLRVl9IiBdIHx8IHByaW50ZiAtdiAiJHtLRVl9IiAnJXMnICIke1ZBTH0iCgkJCQkJOzsKCQkJZXNhYwoJCWRvbmUgPCAiJHtGfSIKCWZpCmRvbmUKClZFUlNJT049IiR7VFJVRU5BU19DTEVWSVNfVkVSU0lPTjotJHtERUZBVUxUX1ZFUlNJT059fSIKRE9IPSIke1RSVUVOQVNfQ0xFVklTX0RPSF9VUkw6LWh0dHBzOi8vMS4xLjEuMS9kbnMtcXVlcnl9IgoKaWYgWyAtbiAiJHtUUlVFTkFTX0NMRVZJU19FRklfVVJMfSIgXQp0aGVuCglVUkw9IiR7VFJVRU5BU19DTEVWSVNfRUZJX1VSTH0iCmVsaWYgWyAiJHtWRVJTSU9OfSIgPSAnbGF0ZXN0JyBdCnRoZW4KCVVSTD0iJHtSRVBPfS9yZWxlYXNlcy9sYXRlc3QvZG93bmxvYWQvQk9PVHg2NC5FRkkiCmVsc2UKCVVSTD0iJHtSRVBPfS9yZWxlYXNlcy9kb3dubG9hZC8ke1ZFUlNJT059L0JPT1R4NjQuRUZJIgpmaQoKRFNUPSIke01OVH0vJHtFRkk6LWJvb3QvZWZpfS9FRkkvZGViaWFuIgpta2RpciAtcCAiJHtEU1R9IgoKVE1QPSIkKG1rdGVtcCAtZCkiCnRyYXAgJ3JtIC1SZiAiJHtUTVB9IicgRVhJVAoKZnVuY3Rpb24gOjpmZXRjaCB7Cglsb2NhbCBTUkM9IiR7MX0iCglsb2NhbCBPVVQ9IiR7Mn0iCglsb2NhbCAtYSBBUkdTPSgtZnNTTCAtLXJldHJ5IDMgLS1jb25uZWN0LXRpbWVvdXQgMzAgLS1tYXgtdGltZSA2MDAgLW8gIiR7T1VUfSIpCgoJaWYgWyAiJHtET0h9IiAhPSAnbm9uZScgXSAmJiBjdXJsICIke0FSR1NbQF19IiAtLWRvaC11cmwgIiR7RE9IfSIgIiR7U1JDfSIKCXRoZW4KCQlyZXR1cm4gMAoJZmkKCgljdXJsICIke0FSR1NbQF19IiAiJHtTUkN9Igp9CgpmdW5jdGlvbiA6OnZlcmlmeSB7Cglsb2NhbCBGSUxFPSIkezF9IgoJbG9jYWwgU1VNCgoJaWYgWyAtbiAiJHtUUlVFTkFTX0NMRVZJU19FRklfU0hBMjU2fSIgXQoJdGhlbgoJCVNVTT0iJHtUUlVFTkFTX0NMRVZJU19FRklfU0hBMjU2fSIKCWVsc2UKCQk6OmZldGNoICIke1VSTCUvKn0vU0hBMjU2U1VNUyIgIiR7VE1QfS9TSEEyNTZTVU1TIiB8fCByZXR1cm4gMQoJCVNVTT0iJChhd2sgJyQyID09ICJCT09UeDY0LkVGSSIgfHwgJDIgPT0gIipCT09UeDY0LkVGSSIgeyBwcmludCAkMTsgfScgIiR7VE1QfS9TSEEyNTZTVU1TIikiCglmaQoKCVtbICIke1NVTX0iID1+IF5bMC05YS1mXXs2NH0kIF1dIHx8IHJldHVybiAxCglbICIkKHNoYTI1NnN1bSA8ICIke0ZJTEV9IiB8IGF3ayAneyBwcmludCAkMTsgfScpIiA9ICIke1NVTX0iIF0gfHwgcmV0dXJuIDEKCgkjIEEgUEUgaW1hZ2Ugc3RhcnRzIHdpdGggIk1aIi4KCVsgIiQoaGVhZCAtYyAyICIke0ZJTEV9IikiID0gJ01aJyBdCn0KCk5FVz0nJwpGRVRDSEVEPScnCgppZiA6OmZldGNoICIke1VSTH0iICIke1RNUH0vQk9PVHg2NC5FRkkiICYmIDo6dmVyaWZ5ICIke1RNUH0vQk9PVHg2NC5FRkkiCnRoZW4KCU5FVz0iJHtUTVB9L0JPT1R4NjQuRUZJIgoJRkVUQ0hFRD0neWVzJwoJZWNobyAidHJ1ZW5hcy1jbGV2aXM6IGluc3RhbGxpbmcgJHtVUkx9IiA+JjIKZWxzZQoJZWNobyAidHJ1ZW5hcy1jbGV2aXM6IGNvdWxkIG5vdCBkb3dubG9hZCBhbmQgdmVyaWZ5ICR7VVJMfSIgPiYyCgoJZm9yIEYgaW4gJy9ydW4vdHJ1ZW5hcy1jbGV2aXMvZ3J1Yng2NC5lZmkucHJldicgIiR7REFUQX0vQk9PVHg2NC5FRkkiICIke01OVH0ke0RBVEF9L0JPT1R4NjQuRUZJIgoJZG8KCQlpZiBbIC1zICIke0Z9IiBdICYmIFsgIiQoaGVhZCAtYyAyICIke0Z9IikiID0gJ01aJyBdCgkJdGhlbgoJCQlORVc9IiR7Rn0iCgkJCWVjaG8gInRydWVuYXMtY2xldmlzOiByZWluc3RhbGxpbmcgdGhlIHByZXZpb3VzIGltYWdlIGZyb20gJHtGfSIgPiYyCgkJCWJyZWFrCgkJZmkKCWRvbmUKZmkKCmlmIFsgLXogIiR7TkVXfSIgXQp0aGVuCgllY2hvICd0cnVlbmFzLWNsZXZpczogbm8gWkZTQm9vdE1lbnUgaW1hZ2UgdG8gaW5zdGFsbCcgPiYyCglleGl0IDEKZmkKCmNwICIke05FV30iICIke0RTVH0vLmdydWJ4NjQuZWZpLnRtcCIKc3luYyAtZiAiJHtEU1R9Ly5ncnVieDY0LmVmaS50bXAiIDI+L2Rldi9udWxsIHx8IHN5bmMKbXYgLWYgIiR7RFNUfS8uZ3J1Yng2NC5lZmkudG1wIiAiJHtEU1R9L2dydWJ4NjQuZWZpIgoKIyBLZWVwIGEgY29weSBvZiB3aGF0IHdhcyBkb3dubG9hZGVkIGFuZCB0aGUgc2V0dGluZ3MgdGhhdCBnYXZlIGl0IGluIHRoZQojIGluc3RhbGxlZCBzeXN0ZW0sIGZvciBsYXRlciB1cGRhdGVzLgppZiBbIC1uICIke0ZFVENIRUR9IiBdICYmIFsgLWQgIiR7TU5UfS9kYXRhIiBdCnRoZW4KCW1rZGlyIC1wICIke01OVH0ke0RBVEF9IgoJY3AgIiR7TkVXfSIgIiR7TU5UfSR7REFUQX0vLkJPT1R4NjQuRUZJLnRtcCIKCW12IC1mICIke01OVH0ke0RBVEF9Ly5CT09UeDY0LkVGSS50bXAiICIke01OVH0ke0RBVEF9L0JPT1R4NjQuRUZJIgoKCXsKCQllY2hvICJUUlVFTkFTX0NMRVZJU19WRVJTSU9OPSR7VkVSU0lPTn0iCgkJWyAteiAiJHtUUlVFTkFTX0NMRVZJU19FRklfVVJMfSIgXSB8fCBlY2hvICJUUlVFTkFTX0NMRVZJU19FRklfVVJMPSR7VFJVRU5BU19DTEVWSVNfRUZJX1VSTH0iCgkJWyAteiAiJHtUUlVFTkFTX0NMRVZJU19FRklfU0hBMjU2fSIgXSB8fCBlY2hvICJUUlVFTkFTX0NMRVZJU19FRklfU0hBMjU2PSR7VFJVRU5BU19DTEVWSVNfRUZJX1NIQTI1Nn0iCgkJWyAteiAiJHtUUlVFTkFTX0NMRVZJU19ET0hfVVJMfSIgXSB8fCBlY2hvICJUUlVFTkFTX0NMRVZJU19ET0hfVVJMPSR7VFJVRU5BU19DTEVWSVNfRE9IX1VSTH0iCgl9ID4gIiR7TU5UfSR7REFUQX0vLmNvbmZpZy50bXAiCgltdiAtZiAiJHtNTlR9JHtEQVRBfS8uY29uZmlnLnRtcCIgIiR7TU5UfSR7REFUQX0vY29uZmlnIgpmaQo=' | base64 -d > "\${F}"
chmod +x "\${F}"

F="\${D}/truenas-clevis-sync"
echo -n 'IyEvYmluL2Jhc2ggLWUKCiMgQ29waWVzIGVhY2ggVHJ1ZU5BUyBib290IGVudmlyb25tZW50J3Mga2VybmVsIGFuZCBjb21tYW5kIGxpbmUgZnJvbQojIGdydWIuY2ZnIHRvIHRoZSBwcm9wZXJ0aWVzIFpGU0Jvb3RNZW51IGJvb3RzIGZyb206CiMgICBvcmcuemZzYm9vdG1lbnU6YWN0aXZlPW9uCiMgICBvcmcuemZzYm9vdG1lbnU6a2VybmVsPTx2ZXJzaW9uIG9mIHRoZSBrZXJuZWwgZ3J1Yi5jZmcgYm9vdHM+CiMgICBvcmcuemZzYm9vdG1lbnU6Y29tbWFuZGxpbmU9PGl0cyBvcHRpb25zPgojCiMgUnVuIGJ5IHVwZGF0ZS1ncnViLCBhbmQgYnkgdHJ1ZW5hcy1jbGV2aXMtc3luYy5wYXRoIHdoZW5ldmVyIFRydWVOQVMKIyByZXdyaXRlcyBncnViLmNmZyBpdHNlbGYgKGtlcm5lbCBvcHRpb25zLCBzZXJpYWwgY29uc29sZSwgZGVidWcga2VybmVsKS4KIwojIFVzYWdlOiB0cnVlbmFzLWNsZXZpcy1zeW5jIFtST09UXSAgIChST09UOiB3aGVyZSB0aGUgQkUgaXMgbW91bnRlZCkKCk1OVD0iJHsxfSIKQ0ZHPSIke01OVH0vYm9vdC9ncnViL2dydWIuY2ZnIgoKaWYgISBQT09MPSIkKGZpbmRtbnQgLW4gLW8gJ1NPVVJDRScgLU0gIiR7TU5UfS9ib290L2dydWIiKSIgfHwgWyAhIC1yICIke0NGR30iIF0KdGhlbgoJZWNobyAidHJ1ZW5hcy1jbGV2aXMtc3luYzogJHtNTlR9L2Jvb3QvZ3J1YiBpcyBub3QgbW91bnRlZCIgPiYyCglleGl0IDAKZmkKUE9PTD0iJHtQT09MJSUvKn0iCgpST1dTPSIkKHpmcyBnZXQgLUggLW8gJ25hbWUsdmFsdWUnIC1zICdsb2NhbCcgJ3RydWVuYXM6a2VybmVsX3ZlcnNpb24nIDI+L2Rldi9udWxsKSIgfHwgUk9XUz0nJwoKZm9yIEtERVYgaW4gJChhd2sgLXYgInByZT0ke1BPT0x9LyIgJ2luZGV4KCQxLCBwcmUpID09IDEgeyBwcmludCAkMTsgfScgPDw8ICIke1JPV1N9IikKZG8KCSMgVGhlIGZpcnN0IGBsaW51eGAgbGluZSBmb3IgdGhpcyBCRTogImxpbnV4IC9ST09ULzxiZT5AL2Jvb3Qvdm1saW51ei08dmVyPiA8b3B0aW9ucz4iLgoJTElORT0iJChhd2sgLXYgInBhdGg9JHtLREVWIyIke1BPT0x9In1AL2Jvb3Qvdm1saW51ei0iICckMSA9PSAibGludXgiICYmIGluZGV4KCQyLCBwYXRoKSA9PSAxIHsgcHJpbnQ7IGV4aXQ7IH0nIDwgIiR7Q0ZHfSIpIgoKCWlmIFsgLXogIiR7TElORX0iIF0KCXRoZW4KCQljb250aW51ZQoJZmkKCglLVkVSPSIkKGF3ayAneyBzdWIoLy4qQFwvYm9vdFwvdm1saW51ei0vLCAiIiwgJDIpOyBwcmludCAkMjsgfScgPDw8ICIke0xJTkV9IikiCglDTURTPSIkKGF3ayAneyAkMSA9ICIiOyAkMiA9ICIiOyBzdWIoIl4iIEZTICIrIiwgIiIpOyBwcmludDsgfScgPDw8ICIke0xJTkV9IikiCgoJemZzIHNldCAnb3JnLnpmc2Jvb3RtZW51OmFjdGl2ZT1vbicgIiR7S0RFVn0iCgl6ZnMgc2V0ICJvcmcuemZzYm9vdG1lbnU6Y29tbWFuZGxpbmU9JHtDTURTfSIgIiR7S0RFVn0iCgl6ZnMgc2V0ICJvcmcuemZzYm9vdG1lbnU6a2VybmVsPSR7S1ZFUn0iICIke0tERVZ9Igpkb25lCg==' | base64 -d > "\${F}"
chmod +x "\${F}"

F="\${D}/update-grub"
echo -n 'IyEvYmluL2Jhc2ggLWUKCiMgUnVucyB0aGUgcmVhbCB1cGRhdGUtZ3J1YiwgdGhlbiBjb3BpZXMgZWFjaCBib290IGVudmlyb25tZW50J3Mga2VybmVsIGFuZAojIGNvbW1hbmQgbGluZSBmcm9tIGdydWIuY2ZnIHRvIHRoZSBaRlNCb290TWVudSBwcm9wZXJ0aWVzLgoKaWYgWyAiJHswIyMqL30iID0gJ2Nocm9vdCcgXQp0aGVuCglNTlQ9IiR7MX0iCmZpCgoiL3Vzci9zYmluLyR7MCMjKi99IiAiJHtAfSIKCnRydWVuYXMtY2xldmlzLXN5bmMgIiR7TU5UfSIK' | base64 -d > "\${F}"
chmod +x "\${F}"

# ... EMBED

D="\${MNT}/root/.local/bin"
mkdir -p "\${D}"

F="\${D}/clevis"
echo '#!/bin/bash -e' > "\${F}"
echo 'echo -e "\${0##*/}: This tool needs to be executed from ZFSBootMenu." && exit 2' >> "\${F}"
chmod +x "\${F}"

# Keep the ZFSBootMenu properties in step with grub.cfg when TrueNAS
# regenerates it without update-grub (kernel options, debug kernel, ...).
D="\${MNT}/etc/systemd/system"
mkdir -p "\${D}/multi-user.target.wants"

cat << UNIT > "\${D}/truenas-clevis-sync.service"
[Unit]
Description=Copy the TrueNAS kernel command line to ZFSBootMenu
ConditionPathIsMountPoint=/boot/grub

[Service]
Type=oneshot
ExecStart=/root/.local/sbin/truenas-clevis-sync
UNIT

cat << UNIT > "\${D}/truenas-clevis-sync.path"
[Unit]
Description=Watch grub.cfg for truenas-clevis

[Path]
PathChanged=/boot/grub/grub.cfg

[Install]
WantedBy=multi-user.target
UNIT

ln -sf '../truenas-clevis-sync.path' "\${D}/multi-user.target.wants/truenas-clevis-sync.path"
EOF
chmod 0755 "${F}"


F="${D}/patch-systemd-system-conf"
cat << EOF > "${F}"
#!/bin/sh
set -e

MNT='/root'

sed -i 's|#DefaultEnvironment=|DefaultEnvironment="PATH=/root/.local/sbin:/root/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"|' "\${MNT}/etc/systemd/system.conf"
EOF
chmod 0755 "${F}"

find . -mindepth 1 | cpio -o -H 'newc' -R '0:0' --quiet > "${RUNZBM}/extra.cpio"

# Archives must start on a 4-byte boundary; the kernel skips zero padding.
SIZE="$(stat -c '%s' "${INITRD}")"
{
	cat "${INITRD}"
	head -c "$(( (4 - SIZE % 4) % 4 ))" /dev/zero
	cat "${RUNZBM}/extra.cpio"
} > "${OUT}.tmp"
rm -f "${RUNZBM}/extra.cpio"

mv -f "${OUT}.tmp" "${OUT}"
printf '%s\n' "${INITRD}" > "${SRC}"
