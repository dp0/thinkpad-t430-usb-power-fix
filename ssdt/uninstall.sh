#!/bin/sh
# Remove the PUBS ACPI overlay. Run as root.
set -e
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
rm -f /etc/initramfs-tools/hooks/acpi_override /etc/initramfs-tools/acpi_override.cpio
update-initramfs -u -k all
echo "Removed. (If the system won't boot, pick the .pre-pubsfix initrd via GRUB 'e' or a live USB.)"
