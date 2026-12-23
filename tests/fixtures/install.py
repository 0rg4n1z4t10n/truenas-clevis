# Stand-in for truenas_installer/install.py: only the boot pool creation that
# docs/make.sh edits, in the shape TrueNAS 25.10 to 28 use.

BOOT_POOL = "boot-pool"


async def create_boot_pool(devices):
    await run(
        [
            "zpool", "create", "-f",
            "-o", "ashift=12",
            "-o", "cachefile=none",
            "-o", "compatibility=grub2",
            "-O", "acltype=off",
            "-O", "canmount=off",
            "-O", "compression=on",
            "-O", "devices=off",
            "-O", "mountpoint=none",
            "-O", "normalization=formD",
            "-O", "relatime=on",
            "-O", "xattr=sa",
            BOOT_POOL,
        ] +
        (["mirror"] if len(devices) > 1 else []) +
        devices
    )
