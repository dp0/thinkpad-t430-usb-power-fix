#!/bin/sh
# Install the PUBS ACPI overlay into the initramfs. Run as root.
set -e
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
HERE=$(cd "$(dirname "$0")" && pwd)
KVER=$(uname -r)
cp -n /boot/initrd.img-$KVER /boot/initrd.img-$KVER.pre-pubsfix   # rollback copy
T=$(mktemp -d); mkdir -p $T/kernel/firmware/acpi
cp "$HERE/pubsfix.aml" $T/kernel/firmware/acpi/
(cd $T && find kernel | cpio -H newc -o --quiet) > /etc/initramfs-tools/acpi_override.cpio
rm -rf $T
cat > /etc/initramfs-tools/hooks/acpi_override <<'H'
#!/bin/sh
[ "$1" = prereqs ] && exit 0
. /usr/share/initramfs-tools/hook-functions
prepend_earlyinitramfs /etc/initramfs-tools/acpi_override.cpio
H
chmod 755 /etc/initramfs-tools/hooks/acpi_override
update-initramfs -u -k all
echo "Installed. Backup: /boot/initrd.img-$KVER.pre-pubsfix"
