#!/bin/bash -e

# Decrypt the key of the encryption root ZFSBootMenu is about to unlock with
# its Clevis bindings. Each slot is tried for at most CLEVIS_ZFS_TIMEOUT
# seconds; on failure, 20-* asks for the passphrase.

exec clevis zfs dump -d "${ZBM_ENCRYPTION_ROOT}"
