#!/bin/sh
# Build a patched DSDT from THIS machine's firmware tables and load it via
# the initramfs (PUBS._OFF becomes a no-op). Run as root. Needs acpica-tools.
# Remove it (uninstall.sh) BEFORE any BIOS update: a stale DSDT override
# would replace the new firmware's table.
set -e
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
HERE=$(cd "$(dirname "$0")" && pwd)
KVER=$(uname -r)
command -v iasl >/dev/null || { echo "iasl missing: apt install acpica-tools" >&2; exit 1; }

W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
cd "$W"
cp /sys/firmware/acpi/tables/DSDT DSDT.dat
for t in /sys/firmware/acpi/tables/SSDT*; do
    # skip our own overlay if it is currently loaded
    head -c 24 "$t" | grep -q PUBSFIX && continue
    cp "$t" "$(basename "$t").dat"
done
iasl -e SSDT*.dat -d DSDT.dat >/dev/null
python3 -I "$HERE/patch_dsdt.py" DSDT.dsl > dsdt.dsl
# -oa: no optimisations, keeps the recompiled table close to the original
iasl -oa -p dsdt dsdt.dsl > iasl.log 2>&1 || { cat iasl.log >&2; echo "compile failed" >&2; exit 1; }
tail -1 iasl.log

mkdir -p kernel/firmware/acpi && cp dsdt.aml kernel/firmware/acpi/dsdt.aml
cp -n /boot/initrd.img-$KVER /boot/initrd.img-$KVER.pre-pubsfix
find kernel | cpio -H newc -o --quiet > /etc/initramfs-tools/acpi_override.cpio
cat > /etc/initramfs-tools/hooks/acpi_override <<'H'
#!/bin/sh
[ "$1" = prereqs ] && exit 0
. /usr/share/initramfs-tools/hook-functions
prepend_earlyinitramfs /etc/initramfs-tools/acpi_override.cpio
H
chmod 755 /etc/initramfs-tools/hooks/acpi_override
update-initramfs -u -k all
echo "Installed patched DSDT. Backup initrd: /boot/initrd.img-$KVER.pre-pubsfix"
