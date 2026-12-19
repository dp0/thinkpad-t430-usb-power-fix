# Investigation notes

This is how the fault was narrowed down, including the dead ends, for anyone debugging something similar. The fix itself is in the [README](README.md).

## Starting point

An RTL-SDR dongle wouldn't enumerate in any T430 port, although it worked on another PC. At first this looked like a loose plug. Then known-good USB drives failed too, in every port, so the dongle was never the problem.

## Ruled out

| What | Result |
|---|---|
| USB extension cable | Irrelevant: nothing enumerated with or without it. |
| udev monitor, `lsusb`, `dmesg` | Zero USB events after boot. Not even enumeration errors. |
| xHCI `portsc` registers (debugfs) | Every port `Powered Not-connected` with a drive inserted. The controller itself saw nothing. |
| USB runtime PM | Hubs and ports kept awake with `power/control=on`, plus usbcore/xhci/ehci dynamic debug: no port activity at all. |
| Package or kernel changes | None since the day it last worked. |
| BIOS settings | Security → I/O Port Access → USB Port enabled. Always On USB, USB UEFI BIOS Support and USB 3.0 Mode all tried. |
| Flat CMOS coin cell, full power drain (battery and AC out) | Coin cell replaced and settings now persist: no change. |
| xHCI/EHCI port routing (`XUSB2PR` etc.) | With USB 3.0 Mode = Disabled (EHCI only): no change. |
| USB host drivers | `modprobe.blacklist=ehci_pci,xhci_pci`: the phone still stopped charging after GRUB. |

## The turning points

1. **F12 boot menu** listed the USB drives. So the hardware was fine, and the fault was in the OS.
2. **A phone used as a 5 V probe:** it charged during POST and stopped the instant the kernel started.
3. **`acpi=off`:** the phone kept charging and enumerated. So the cause was in ACPI.
4. **The DSDT** showed the power resource `PUBS`, which switches the USB supply through EC bit `HUBS`, in `_PR0` and `_PRW` of every USB controller. sysfs showed `resource_in_use=0`, and the controllers' ACPI companions were D3hot while PCI said D0.
5. **EC register `0x3B`** (via `ec_sys`) read `0x10` (`HUBS`=1) whenever the ports had power. So `_STA` was trustworthy.

## Things that worked partially, or not at all

### Rebinding `ehci-pci`: no effect
The PCI devices were already in D0, so no platform power transition happened and `_ON` was never called.

### Runtime-suspend cycle: works, but only as a workaround
Forcing an idle controller through a real D3→D0 transition makes Linux call `PUBS._ON`. The 5 V returns, and devices enumerate after a replug:

```sh
D=/sys/bus/pci/devices/0000:00:1d.0
echo auto > $D/power/control      # wait until power/runtime_status = suspended
echo on   > $D/power/control      # resume -> PUBS._ON
```

A systemd oneshot plus a `system-sleep` hook could run this at every boot and resume. It was dropped because it treats the symptom after the fact, and devices plugged in at boot need replugging.

### SSDT overlay calling `PUBS._ON` in `_INI`: does not work
The idea was to add a table through the initramfs, without replacing the DSDT:

```asl
DefinitionBlock ("", "SSDT", 2, "HACK", "PUBSFIX", 0x00000001)
{
    External (\_SB.PCI0.LPC.EC.PUBS._ON, MethodObj)
    Device (\_SB.PUBF)
    {
        Name (_HID, "PUBF0001")
        Method (_INI, 0, NotSerialized) { \_SB.PCI0.LPC.EC.PUBS._ON () }
    }
}
```

It loaded ("Table Upgrade: install") and ran, and `PUBS` was on when Linux first read it. But the dyndbg trace showed `acpi_power_wakeup_list_init()` turning it off again 26 ms later, during the scan, because it was an unreferenced wakeup resource. An SSDT can't redefine `PUBS._OFF`, and no SSDT object can take a reference on `PUBS` before that point. That is what led to the DSDT patch.

## Unexplained

The ports worked under the same kernel a few days earlier. What differed in the firmware or EC state on that boot is unknown: possibly the flat CMOS cell, a battery swap, or a crash in between. Replacing the CMOS cell didn't bring that behaviour back.

## Useful commands

```sh
# ACPI power-resource and device-PM tracing (kernel command line)
dyndbg="file drivers/acpi/power.c +p; file drivers/acpi/device_pm.c +p"

# dump and decompile the ACPI tables (root)
cp /sys/firmware/acpi/tables/DSDT /sys/firmware/acpi/tables/SSDT* .
iasl -e SSDT* -d DSDT

# read EC RAM (root): byte 0x3B, bit 4 = HUBS
modprobe ec_sys; od -An -tx1 -j 0x3b -N1 /sys/kernel/debug/ec/ec0/io

# xHCI port status registers (root, debugfs)
cat /sys/kernel/debug/usb/xhci/0000:00:14.0/ports/port*/portsc
```
