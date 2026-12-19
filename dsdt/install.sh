#!/bin/sh
# Build a patched DSDT from THIS machine's firmware tables (PUBS._OFF becomes
# a no-op) and load it at boot through the initramfs.
#
# Usage: sudo sh install.sh [--force]
#   --force  skip the ThinkPad T430 model check
#
# Run uninstall.sh before downgrading or reinstalling the BIOS (see README).
set -e
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
HERE=$(cd "$(dirname "$0")" && pwd)
KVER=$(uname -r)
HOOK=/etc/initramfs-tools/hooks/t430-pubsfix
CPIO=/etc/initramfs-tools/t430-pubsfix.cpio
OLD_HOOK=/etc/initramfs-tools/hooks/acpi_override        # name used by early versions
OLD_CPIO=/etc/initramfs-tools/acpi_override.cpio
FORCE=0; [ "$1" = "--force" ] && FORCE=1

die() { echo "install.sh: $*" >&2; exit 1; }
# Our own hook from early versions, matched byte-for-byte (never touch anyone else's)
old_hook_is_ours() {
    [ -e "$OLD_HOOK" ] && [ "$(cat "$OLD_HOOK")" = "$(printf '%s\n' '#!/bin/sh' '[ "$1" = prereqs ] && exit 0' '. /usr/share/initramfs-tools/hook-functions' 'prepend_earlyinitramfs /etc/initramfs-tools/acpi_override.cpio')" ]
}

[ "$(id -u)" = 0 ] || die "run as root"
command -v iasl >/dev/null || die "iasl missing: apt install acpica-tools"
[ -r /usr/share/initramfs-tools/hook-functions ] || die "initramfs-tools not found (Debian/Ubuntu only)"

# Only for the machine this was written for, unless forced
MODEL="$(cat /sys/class/dmi/id/product_version 2>/dev/null)"
case "$MODEL" in
    *T430*) ;;
    *) [ $FORCE = 1 ] || die "this is '$MODEL', not a ThinkPad T430 (use --force to override)" ;;
esac

# The kernel must support ACPI table upgrades via the initrd
if [ -r /boot/config-$KVER ]; then
    grep -q '^CONFIG_ACPI_TABLE_UPGRADE=y' /boot/config-$KVER \
        || die "kernel $KVER lacks CONFIG_ACPI_TABLE_UPGRADE=y; the override would be ignored"
else
    echo "install.sh: warning: /boot/config-$KVER not found, cannot check CONFIG_ACPI_TABLE_UPGRADE" >&2
fi

# Don't clobber someone else's ACPI override under the old generic name
if [ -e "$OLD_HOOK" ] && ! old_hook_is_ours; then
    die "$OLD_HOOK exists and is not ours; remove it first"
fi

# --- build (nothing outside the temp dir is touched until this succeeds) ---
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
cd "$W"
cp /sys/firmware/acpi/tables/DSDT DSDT.dat
for t in /sys/firmware/acpi/tables/SSDT*; do
    [ -e "$t" ] && cp "$t" "$(basename "$t").dat"
done
if ls SSDT*.dat >/dev/null 2>&1; then
    iasl -e SSDT*.dat -d DSDT.dat > iasl-d.log 2>&1 || { cat iasl-d.log >&2; die "decompile failed"; }
else
    iasl -d DSDT.dat > iasl-d.log 2>&1 || { cat iasl-d.log >&2; die "decompile failed"; }
fi
python3 -I "$HERE/patch_dsdt.py" DSDT.dsl > dsdt.dsl
# -oa: no optimisations, keeps the recompiled table close to the original
iasl -oa -p dsdt dsdt.dsl > iasl.log 2>&1 || { cat iasl.log >&2; die "compile failed"; }
tail -1 iasl.log
mkdir -p kernel/firmware/acpi && cp dsdt.aml kernel/firmware/acpi/dsdt.aml
find kernel | cpio -H newc -o --quiet > pubsfix.cpio

# --- back up every initrd that doesn't yet carry an override (rollback copies) ---
has_override() { lsinitramfs "$1" 2>/dev/null | grep -qE '^kernel/firmware/acpi/[^/]+\.aml$'; }
todo=""; need=0
for f in /boot/initrd.img-*; do
    case "$f" in *.pre-pubsfix) continue ;; esac
    [ -e "$f.pre-pubsfix" ] && continue
    if has_override "$f"; then
        echo "install.sh: note: $f already contains an ACPI override; not backed up" >&2
        continue
    fi
    todo="$todo $f"; need=$((need + $(stat -c %s "$f")))
done
avail=$(( $(df -P -B1 /boot | awk 'NR==2 {print $4}') ))
# backups plus headroom for update-initramfs to write each new image
[ $((need * 2)) -lt "$avail" ] || die "not enough space in /boot for backups (need ~$((need * 2 / 1048576)) MB)"
for f in $todo; do cp -p "$f" "$f.pre-pubsfix"; done

# --- install; roll back the hook if the initramfs rebuild fails ---
rollback() {
    rm -f "$HOOK" "$CPIO"
    die "update-initramfs failed; hook removed. Fix the cause (e.g. free space in /boot) and re-run."
}
old_hook_is_ours && rm -f "$OLD_HOOK" "$OLD_CPIO"   # migrate from the early file names
install -m644 pubsfix.cpio "$CPIO"
cat > "$HOOK" <<'H'
#!/bin/sh
# t430-pubsfix: prepend the patched DSDT (github.com/dp0/thinkpad-t430-usb-power-fix)
[ "$1" = prereqs ] && exit 0
. /usr/share/initramfs-tools/hook-functions
prepend_earlyinitramfs /etc/initramfs-tools/t430-pubsfix.cpio
H
chmod 755 "$HOOK"
update-initramfs -u -k all || rollback

echo "Installed. Reboot, then check: lsusb; dmesg | grep -i 'table upgrade'"
echo "Pristine initrds are saved as /boot/initrd.img-*.pre-pubsfix (uninstall.sh removes them)."
