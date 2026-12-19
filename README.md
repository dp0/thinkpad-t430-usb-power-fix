# ThinkPad T430: external USB ports have no power under Linux

On a ThinkPad T430, all external USB ports can lose their 5 V supply the moment the Linux kernel starts. The BIOS sees USB devices, so they are listed in the F12 boot menu, and a phone charges during POST. As soon as the kernel takes over, the power drops and nothing ever enumerates.

This repo explains the cause and fixes it with a small patch to the machine's ACPI DSDT, built locally and loaded through the initramfs.

> **Status:** verified on one T430 (BIOS 2.53, Debian 13, kernel 6.12). The ports have power from boot, and devices enumerate normally. Other T430s, BIOS versions and similar models (X230, T530, W530) share this DSDT design but are untested. For everything that was tried along the way, including what didn't work, see [INVESTIGATION.md](INVESTIGATION.md).

## Symptoms

- No external USB device appears in `lsusb` or `dmesg`, in any port, on either the xHCI or EHCI controller. Internal USB devices (Bluetooth, smart card reader) still work.
- A phone charges at the BIOS/POST screen and stops charging just after GRUB, before the initramfs prompt.
- The F12 boot menu lists USB drives normally.
- Changing the BIOS USB options makes no difference.
- Booting with **`acpi=off` makes everything work**, so the cause is in ACPI.

Tested on: T430 (2349), BIOS G1ET93WW 2.53, EC 1.10, Debian 13, kernel 6.12.

## Root cause

The T430 DSDT defines an ACPI power resource for the USB port supply, which the embedded controller switches through bit `HUBS`:

```
\_SB.PCI0.LPC.EC.PUBS
    _STA -> returns EC.HUBS
    _ON  -> EC.HUBS = 1
    _OFF -> EC.HUBS = 0
```

`PUBS` is the only entry in `_PR0`/`_PR1`/`_PR2`/`_PRW` of all three USB controllers (`XHCI`, `EHC1`, `EHC2`).

At boot, the firmware leaves `PUBS` on. During the ACPI namespace scan, Linux processes each USB controller's `_PRW` (wakeup) package. In `acpi_power_wakeup_list_init()` (drivers/acpi/power.c), it **turns off any wakeup power resource that is on but has no references yet**. Nothing has claimed `PUBS` at that point, so `_OFF` runs and the 5 V is cut. Moments later the controllers' initial power state is inferred from their `_PR0` list (still `PUBS`, now off), so they are recorded as **D3hot** even though PCI has them in **D0**. No D3→D0 transition ever happens, so **nothing calls `PUBS._ON` again**.

The trace from a boot with `dyndbg="file drivers/acpi/power.c +p; file drivers/acpi/device_pm.c +p"`:

```
0.1688  ACPI: \_SB_.PCI0.LPC_.EC__.PUBS: Power resource is on
0.1951  ACPI: \_SB_.PCI0.LPC_.EC__.PUBS: Power resource turned off
0.1977  ACPI: \_SB_.PCI0.XHCI: Initial power state: D3hot   (same for EHC1, EHC2)
```

Check whether a system is affected:

```sh
cat /sys/bus/acpi/devices/LNXPOWER:00/path              # \_SB_.PCI0.LPC_.EC__.PUBS
cat /sys/bus/acpi/devices/LNXPOWER:00/resource_in_use   # 0
grep . /sys/bus/acpi/devices/*/power_state 2>/dev/null   # EHC1/EHC2/XHCI show D3hot
cat /sys/bus/pci/devices/0000:00:1d.0/power_state       # ...but PCI says D0
```

This behaviour was introduced by commit [7a63296d6f57](https://git.kernel.org/linus/7a63296d6f57) "ACPI: PM: Turn off unused wakeup power resources" (Linux 5.16, 2021). It carries `Fixes:` [b5d667eb392e](https://git.kernel.org/linus/b5d667eb392e) "ACPI / PM: Take unusual configurations of power resources into account" (Linux 3.9, 2013), which had made the kernel take a reference on wakeup resources that were already on at init. It followed a 2013 report of USB ports losing power after boot ([LKML thread](https://lists.openwall.net/linux-kernel/2013/02/22/505)). No kernel parameter or DMI quirk skips this step: `dmi_leave_unused_power_resources_on` only affects `acpi_turn_off_unused_power_resources()`.

## Fix: patched DSDT

`dsdt/install.sh` builds a patched DSDT **from your own machine's firmware tables**, so no Lenovo code is distributed here. It loads the table through the initramfs, using the kernel's [ACPI table upgrade](https://docs.kernel.org/admin-guide/acpi/initrd_table_override.html) mechanism. This needs `CONFIG_ACPI_TABLE_UPGRADE=y`, which is the default on Debian. `dsdt/patch_dsdt.py` makes three changes:

1. **`PUBS._OFF` becomes a no-op.** Linux can still "turn off" the resource, but the 5 V stays on.
2. It bumps the OEM revision, so the kernel accepts the table as an upgrade.
3. It fixes the one line that doesn't recompile (`Name (_IRC, 0x00)` becomes a `Method`).

The script decompiles with the SSDTs as externals and recompiles with optimisations off (`-oa`). An unpatched round trip comes out within 67 bytes of the original.

```sh
sudo apt install acpica-tools
sudo sh dsdt/install.sh        # --force skips the T430 check; --tables DIR builds from saved copies
sudo reboot
lsusb                                  # external devices are listed
sudo dmesg | grep -i 'table upgrade'   # "Table Upgrade: override [DSDT-LENOVO-TP-G1   ]"
```

What `install.sh` does:

- It refuses to run unless the machine is a T430 (DMI `product_version`; `--force` overrides this) and the running kernel has `CONFIG_ACPI_TABLE_UPGRADE=y`.
- It picks the source tables: `--tables DIR` if given, otherwise the originals it saved on a previous install (if the BIOS is unchanged), otherwise the live tables in `/sys/firmware/acpi/tables`. While an override is active, the live DSDT is the patched one, so if the chosen DSDT is already patched it stops and says what to do. This keeps re-runs from patching a patched table.
- It builds and compiles the patched table in a temporary directory. Nothing under `/etc` or `/boot` changes unless that succeeds, and `patch_dsdt.py` stops if `PUBS` or its `_OFF` method isn't found.
- It saves a pristine copy of every initrd as `/boot/initrd.img-<version>.pre-pubsfix`, skipping any that already contain an ACPI override, after checking there's room in `/boot`.
- It saves the unpatched source tables and the BIOS version (`/sys/class/dmi/id/bios_version`) in `/etc/t430-pubsfix/`.
- It installs `/etc/initramfs-tools/t430-pubsfix.cpio` and the hook `/etc/initramfs-tools/hooks/t430-pubsfix`, then runs `update-initramfs -u -k all`. If that fails, the hook is removed again. The hook only adds the override while the BIOS version matches the saved one; otherwise it prints a warning and leaves it out.

Linux will still report `PUBS` as unused and the controllers as D3hot (`resource_in_use=0`). That is cosmetic: the supply is no longer cut. The trade-off is that Linux can never switch off the USB port supply, which costs negligible power.

To remove it, run `sudo sh dsdt/uninstall.sh`. It removes the hook, the archive and `/etc/t430-pubsfix/`, rebuilds all initrds without them, and then deletes the `.pre-pubsfix` copies. If the system fails to boot, edit the GRUB entry and point `initrd` at the `.pre-pubsfix` image, then run `uninstall.sh`.

### BIOS updates

The override is purely an OS-side change: nothing is flashed, and the firmware itself is untouched. But at every boot, the kernel replaces the firmware's DSDT with the patched copy, which is a snapshot of the **current** BIOS's table under the same OEM IDs.

Two safeguards keep a stale patch from being used after the firmware changes:

1. **The kernel** only applies an override whose OEM revision is **strictly greater** than the firmware table's. The T430's DSDT revision tracks the BIOS version (BIOS 2.53 = `0x2530`, so the patch is `0x2531`). After a BIOS **upgrade**, the old patch is simply ignored.
2. **The hook** compares the BIOS version with the one the patch was built for. After any BIOS change, including a downgrade or a reflash, the next `update-initramfs`, for example on a kernel update, leaves the override out and prints a warning.

Until that next rebuild, the existing initrds still contain the old patch. That's only a problem for a **downgrade or reflash**, where the kernel would still apply it. So, to be safe with any BIOS change:

1. `sudo sh dsdt/uninstall.sh` (or at least `sudo update-initramfs -u -k all` afterwards) and reboot.
2. Change the BIOS.
3. Check whether the USB problem still exists. If it does, `sudo sh dsdt/install.sh` builds a new patch from the new firmware's tables.

Kernel and distribution upgrades need no action. The hook includes the override in every rebuilt initrd.

## License

MIT. See [LICENSE](LICENSE).
