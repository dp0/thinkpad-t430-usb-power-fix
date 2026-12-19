#!/bin/sh
# Build a patched DSDT (PUBS._OFF becomes a no-op) from this machine's own
# firmware tables and load it at boot through the initramfs.
#
# Usage: sudo sh install.sh [--force] [--tables DIR]
#   --force       skip the ThinkPad T430 model check
#   --tables DIR  build from unpatched DSDT/SSDT* copies in DIR, for example
#                 when an override is already active and no originals are saved
#
# The original tables and the BIOS version are kept in /etc/t430-pubsfix/.
# The hook only includes the override while the BIOS version still matches.
set -e
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
HERE=$(cd "$(dirname "$0")" && pwd)
KVER=$(uname -r)
STATE=/etc/t430-pubsfix
HOOK=/etc/initramfs-tools/hooks/t430-pubsfix
CPIO=/etc/initramfs-tools/t430-pubsfix.cpio
OLD_HOOK=/etc/initramfs-tools/hooks/acpi_override        # name used by early versions
OLD_CPIO=/etc/initramfs-tools/acpi_override.cpio

FORCE=0; TABLES=""
while [ $# -gt 0 ]; do
    case "$1" in
        --force) FORCE=1 ;;
        --tables) TABLES="$2"; shift ;;
        *) echo "usage: install.sh [--force] [--tables DIR]" >&2; exit 2 ;;
    esac
    shift
done

die() { echo "install.sh: $*" >&2; exit 1; }
# Our own hook from early versions, matched byte-for-byte (never touch anyone else's)
old_hook_is_ours() {
    [ -e "$OLD_HOOK" ] && [ "$(cat "$OLD_HOOK")" = "$(printf '%s\n' '#!/bin/sh' '[ "$1" = prereqs ] && exit 0' '. /usr/share/initramfs-tools/hook-functions' 'prepend_earlyinitramfs /etc/initramfs-tools/acpi_override.cpio')" ]
}
# OEM ID + OEM table ID (header bytes 10..23) of an ACPI table file
table_ids() { dd if="$1" bs=1 skip=10 count=14 2>/dev/null; }

[ "$(id -u)" = 0 ] || die "run as root"
command -v iasl >/dev/null || die "iasl missing: apt install acpica-tools"
[ -r /usr/share/initramfs-tools/hook-functions ] || die "initramfs-tools not found (Debian/Ubuntu only)"

MODEL="$(cat /sys/class/dmi/id/product_version 2>/dev/null)"
case "$MODEL" in
    *T430*) ;;
    *) [ $FORCE = 1 ] || die "this is '$MODEL', not a ThinkPad T430 (use --force to override)" ;;
esac
BIOS="$(cat /sys/class/dmi/id/bios_version 2>/dev/null)"
[ -n "$BIOS" ] || die "cannot read /sys/class/dmi/id/bios_version"

if [ -r /boot/config-$KVER ]; then
    grep -q '^CONFIG_ACPI_TABLE_UPGRADE=y' /boot/config-$KVER \
        || die "kernel $KVER lacks CONFIG_ACPI_TABLE_UPGRADE=y; the override would be ignored"
else
    echo "install.sh: warning: /boot/config-$KVER not found, cannot check CONFIG_ACPI_TABLE_UPGRADE" >&2
fi

if [ -e "$OLD_HOOK" ] && ! old_hook_is_ours; then
    die "$OLD_HOOK exists and is not ours; remove it first"
fi

# --- choose the source tables ---
#   1. --tables DIR
#   2. originals saved by a previous install, if the BIOS is unchanged
#   3. the live tables in /sys (must not already be patched)
if [ -n "$TABLES" ]; then
    SRC="$TABLES"; FROM="--tables $TABLES"
    [ -r "$SRC/DSDT" ] || die "$SRC/DSDT not found"
    [ "$(table_ids "$SRC/DSDT")" = "$(table_ids /sys/firmware/acpi/tables/DSDT)" ] \
        || die "$SRC/DSDT has different OEM/table IDs from this machine's DSDT"
elif [ -r "$STATE/tables/DSDT" ] && [ "$(cat "$STATE/bios_version" 2>/dev/null)" = "$BIOS" ]; then
    SRC="$STATE/tables"; FROM="saved originals ($BIOS)"
else
    SRC=/sys/firmware/acpi/tables; FROM="live firmware tables ($BIOS)"
fi
echo "install.sh: building from $FROM"

# --- build (nothing outside the temp dir is touched until this succeeds) ---
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
mkdir "$W/orig"
cp "$SRC/DSDT" "$W/orig/DSDT"
for t in "$SRC"/SSDT*; do
    [ -e "$t" ] && cp "$t" "$W/orig/"
done
cd "$W"
cp orig/DSDT DSDT.dat
for t in orig/SSDT*; do [ -e "$t" ] && cp "$t" "$(basename "$t").dat"; done
if ls SSDT*.dat >/dev/null 2>&1; then
    iasl -e SSDT*.dat -d DSDT.dat > iasl-d.log 2>&1 || { cat iasl-d.log >&2; die "decompile failed"; }
else
    iasl -d DSDT.dat > iasl-d.log 2>&1 || { cat iasl-d.log >&2; die "decompile failed"; }
fi
rc=0; python3 -I "$HERE/patch_dsdt.py" --check DSDT.dsl || rc=$?
if [ $rc = 3 ]; then
    die "the source DSDT is already patched (an override is active and no originals are saved).
  Either: sudo sh uninstall.sh, reboot, then run install.sh again,
  or:     pass unpatched copies with --tables DIR (files DSDT, SSDT*)."
elif [ $rc != 0 ]; then
    die "this DSDT doesn't have the expected PUBS structure"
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
# save the unpatched source tables and the BIOS they belong to
if [ "$SRC" != "$STATE/tables" ]; then
    rm -rf "$STATE/tables"; install -d -m700 "$STATE/tables"
    cp orig/* "$STATE/tables/"; chmod 600 "$STATE/tables/"*
fi
printf '%s\n' "$BIOS" > "$STATE/bios_version"
old_hook_is_ours && rm -f "$OLD_HOOK" "$OLD_CPIO"   # migrate from the early file names
install -m644 pubsfix.cpio "$CPIO"
cat > "$HOOK" <<'H'
#!/bin/sh
# t430-pubsfix: prepend the patched DSDT (github.com/dp0/thinkpad-t430-usb-power-fix)
# Only while the BIOS matches the one the patch was built from.
[ "$1" = prereqs ] && exit 0
. /usr/share/initramfs-tools/hook-functions
want="$(cat /etc/t430-pubsfix/bios_version 2>/dev/null)"
have="$(cat /sys/class/dmi/id/bios_version 2>/dev/null)"
if [ -n "$want" ] && [ "$want" = "$have" ]; then
    prepend_earlyinitramfs /etc/initramfs-tools/t430-pubsfix.cpio
else
    echo "W: t430-pubsfix: BIOS is now '$have', patch was built for '$want';" >&2
    echo "W: t430-pubsfix: DSDT override NOT included. Re-run install.sh if still needed." >&2
fi
H
chmod 755 "$HOOK"
update-initramfs -u -k all || rollback

echo "Installed (BIOS $BIOS). Reboot, then check: lsusb; dmesg | grep -i 'table upgrade'"
echo "Pristine initrds are saved as /boot/initrd.img-*.pre-pubsfix (uninstall.sh removes them)."
