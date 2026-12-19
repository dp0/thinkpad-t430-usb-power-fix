#!/bin/sh
# Work around T430 firmware/Linux mismatch: at boot the ACPI power resource
# \_SB.PCI0.LPC.EC.PUBS (EC bit HUBS = 5V to the external USB ports) is read
# as off, the USB controllers' ACPI state is recorded as D3hot while they are
# really in D0, and Linux switches PUBS off as "unused". Cycling an idle USB
# controller through runtime suspend -> resume makes ACPI power PUBS back on.
PUBS=/sys/bus/acpi/devices/LNXPOWER:00/resource_in_use

pubs_on() { [ "$(cat "$PUBS" 2>/dev/null)" = 1 ]; }

pubs_on && { echo "PUBS already on"; exit 0; }

# Try each USB controller (EHCI #1 first: it has no internal devices).
for dev in 0000:00:1d.0 0000:00:14.0 0000:00:1a.0; do
    D=/sys/bus/pci/devices/$dev
    [ -e "$D/driver" ] || continue
    old=$(cat "$D/power/control")
    echo auto > "$D/power/control"
    i=0
    while [ $i -lt 20 ] && [ "$(cat "$D/power/runtime_status")" != suspended ]; do
        sleep 0.5; i=$((i+1))
    done
    echo on > "$D/power/control"
    [ "$old" = auto ] && echo auto > "$D/power/control"
    sleep 1
    if pubs_on; then echo "PUBS switched on via $dev"; exit 0; fi
done

echo "PUBS still off after cycling all USB controllers" >&2
exit 1
