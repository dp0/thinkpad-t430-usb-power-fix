#!/bin/sh
# Remove the patched-DSDT override from the initramfs and rebuild it.
# Run as root, e.g. before downgrading or reinstalling the BIOS.
set -e
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
[ "$(id -u)" = 0 ] || { echo "uninstall.sh: run as root" >&2; exit 1; }

rm -f /etc/initramfs-tools/hooks/t430-pubsfix /etc/initramfs-tools/t430-pubsfix.cpio
rm -rf /etc/t430-pubsfix        # saved original tables + BIOS version
# early versions used generic names; only remove them if they are ours
OLD_HOOK=/etc/initramfs-tools/hooks/acpi_override
# Our own hook from early versions, matched byte-for-byte (never touch anyone else's)
old_hook_is_ours() {
    [ -e "$OLD_HOOK" ] && [ "$(cat "$OLD_HOOK")" = "$(printf '%s\n' '#!/bin/sh' '[ "$1" = prereqs ] && exit 0' '. /usr/share/initramfs-tools/hook-functions' 'prepend_earlyinitramfs /etc/initramfs-tools/acpi_override.cpio')" ]
}
if old_hook_is_ours; then
    rm -f "$OLD_HOOK" /etc/initramfs-tools/acpi_override.cpio
fi

update-initramfs -u -k all

# The rebuilt initrds no longer contain the override, so the backups are redundant
rm -f /boot/initrd.img-*.pre-pubsfix
echo "Removed. Reboot to run on the firmware's own DSDT."
