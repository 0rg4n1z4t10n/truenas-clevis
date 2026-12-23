# truenas-clevis
Clevis on TrueNAS Community

## Getting Started

1. Boot the TrueNAS installation disk in UEFI mode.

2. On the _Console Setup_ screen, select _Shell_.

3. Run the following command:

```sh
. <(curl -L --doh-url 'https://1.1.1.1/dns-query' 'https://github.com/0rg4n1z4t10n/truenas-clevis/releases/latest/download/make.sh')
```

4. Enter your _boot-pool_ encryption passphrase.

5. Proceed with the installation as usual.

6. After rebooting, press _`⎋ Esc`_ in the ZFSBootMenu screen.

7. Enter the passphrase you set for _boot-pool_.

8. Press _`⌃ Ctrl`_ + _`R`_ to enter the recovery shell.

9. Execute `set_rw_pool 'boot-pool'` to reimport the pool as read-write.

10. Use the `clevis zfs bind -d 'boot-pool' "${PIN}" "${CFG}" <<< "${KEY}"` command to bind the ZFS encryption root with Clevis. The key is checked against the pool before anything is written, and the new slot is read back and decrypted before the command reports success. Add `-y` to trust a Tang server's keys without being asked.

11. Press _`⌃ Ctrl`_ + _`⌥ Alt`_ + _`⌦ Del`_ to reboot the system.

12. Upon booting, ZFSBootMenu will use Clevis to unlock _boot-pool_ and continue to TrueNAS.

## Commands

All run from the ZFSBootMenu recovery shell; `DEV` is a ZFS encryption root such as `boot-pool`.

| Command | What it does |
|---|---|
| `clevis zfs bind -d DEV [-s SLT] [-y] PIN CFG < KEY` | Adds a slot (or replaces slot `SLT`) that unlocks `DEV` with `PIN`/`CFG`. Prints the slot. |
| `clevis zfs unbind -d DEV -s SLT` | Removes slot `SLT`; later slots move down by one. |
| `clevis zfs list [-d DEV]` | Lists the slots. |
| `clevis zfs unlock [-d DEV] [-s SLT]` | Loads the key of `DEV` from its slots. |
| `clevis zfs dump [-d DEV] [-s SLT]` | Writes the key of `DEV` to `/run/zfs/DEV.key` (`/` in `DEV` replaced by `:`), only if it unlocks `DEV`. |
| `clevis zfs repair -d DEV` | Restores the slots from their backup after a `bind` or `unbind` was interrupted. |

Each slot is tried for at most 15 seconds at boot (`CLEVIS_ZFS_TIMEOUT`), so an unreachable Tang server falls back to the passphrase prompt instead of holding up boot.

## Tang servers with keys in secure elements

A Tang server whose key lives in a Secure Enclave, a KMS or an HSM only gets the X coordinate from ECDH, so it may answer with the wrong Y ([latchset/tang#159](https://github.com/latchset/tang/issues/159)). The EFI carries `clevis` from [0rg4n1z4t10n/clevis](https://github.com/0rg4n1z4t10n/clevis) (branch `i-159-verified-candidates`), which tries both and uses the one that the binding's authentication tag confirms. Bindings themselves are the standard `ECDH-ES` ones: those made before, or with any other clevis, work with such a server too, and bindings made here can be read by any other clevis when the server's Y is right. Bindings made with v0.0.6 (`ECDH-ES+A256KW`) keep working.

Why it is done this way, what else was tried, and the tests behind it: [docs/decisions/0001-tang-159-flipped-y.md](docs/decisions/0001-tang-159-flipped-y.md).

## Upgrades

On every TrueNAS update the installer calls `grub-install`, and truenas-clevis puts the ZFSBootMenu image of its own release back on the ESP. The image is downloaded and checked against the release's `SHA256SUMS` before anything is replaced; if that fails, the image that was on the ESP (or the copy kept in `/data/subsystems/truenas-clevis/BOOTx64.EFI`) is reinstalled, so an update never leaves the ESP empty.

Settings are read from the environment and from `/data/subsystems/truenas-clevis/config` (`KEY=VALUE` lines, kept across updates):

| Setting | Default |
|---|---|
| `TRUENAS_CLEVIS_VERSION` | the release that installed it; `latest` follows new releases |
| `TRUENAS_CLEVIS_EFI_URL` | that release's `BOOTx64.EFI` |
| `TRUENAS_CLEVIS_EFI_SHA256` | the `SHA256SUMS` next to the URL |
| `TRUENAS_CLEVIS_DOH_URL` | `https://1.1.1.1/dns-query`, then the system resolver; `none` skips DoH |

When TrueNAS rewrites `grub.cfg` itself (kernel options, serial console, debug kernel), `truenas-clevis-sync.path` copies the new kernel and command line to the ZFSBootMenu properties.

## Security notes

- Clevis protects the boot-pool passphrase itself, and the passphrase is what someone with the disks can attack offline. Use a long random one (8 to 512 characters are accepted) and keep it offline: with Clevis it is rarely typed.
- Anyone at the console can press `Esc` in ZFSBootMenu after a Clevis unlock and get a root shell with the pool unlocked, or change the kernel command line. This matches Clevis's network-bound model: the disks are protected when they leave the network, not from someone at the console.
- The EFI is not signed, so Secure Boot has to be off.

## Compromised PINs

The [`zfs change-key` man page](https://openzfs.github.io/openzfs-docs/man/master/8/zfs-change-key.8.html) states the following:

> If the user's key is compromised, `zfs change-key` does not necessarily protect existing or newly-written data from attack. Newly-written data will continue to be encrypted with the same master key as the existing data. The master key is compromised if an attacker obtains a user key and the corresponding wrapped master key. Currently, `zfs change-key` does not overwrite the previous wrapped master key on disk, so it is accessible via forensic analysis for an indeterminate length of time.
>
> In the event of a master key compromise, ideally the drives should be securely erased to remove all the old data (which is readable using the compromised master key), a new pool created, and the data copied back. This can be approximated in place by creating new datasets, copying the data (e.g. using `zfs send` | `zfs recv`), and then clearing the free space with `zpool trim --secure` if supported by your hardware, otherwise `zpool initialize`.

This caveat similarly applies to Clevis bindings. If a Clevis PIN is compromised, `clevis zfs unbind` does not necessarily protect existing or newly written data from attacks as it does not overwrite the previously bound PIN on disk and it remains accessible via forensic analysis for an indeterminate period. Ideally, the drives should be securely erased to remove all the old data, a new pool created, and the data copied back.

A compromised PIN also reveals the passphrase itself, since that is what the slots hold. After `zfs change-key`, bind every slot again with the new passphrase; the master key stays the same, hence the advice above.
