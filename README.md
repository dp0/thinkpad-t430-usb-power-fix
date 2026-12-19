# ThinkPad T430: external USB ports have no power under Linux

On a ThinkPad T430, all external USB ports can lose their 5 V supply the moment the Linux kernel starts. The BIOS sees USB devices, so they are listed in the F12 boot menu, and a phone charges during POST. As soon as the kernel takes over, the power drops and nothing ever enumerates.

This repo explains the cause and fixes it with a one-line change to the machine's ACPI DSDT, built locally and loaded through the initramfs.

> **Status:** verified on real hardware. The ports have power from boot, and devices enumerate normally. For everything that was tried along the way, including what didn't work, see [INVESTIGATION.md](INVESTIGATION.md).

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

No kernel parameter or DMI quirk skips this step. A related `PUBS` problem on the T430 was fixed in 2013 (Linux 3.9, commit [b5d667eb392e](https://git.kernel.org/linus/b5d667eb392ed901fc7ae76869c7a130559e193c), [LKML thread](https://lists.openwall.net/linux-kernel/2013/02/22/505)).

## Fix: patched DSDT

`dsdt/install.sh` builds a patched DSDT **from your own machine's firmware tables**, so no Lenovo code is distributed here. It loads the table through the initramfs, using the kernel's [ACPI table upgrade](https://docs.kernel.org/admin-guide/acpi/initrd_table_override.html) mechanism. This needs `CONFIG_ACPI_TABLE_UPGRADE=y`, which is the default on Debian. `dsdt/patch_dsdt.py` makes three changes:

1. **`PUBS._OFF` becomes a no-op.** Linux can still "turn off" the resource, but the 5 V stays on.
2. It bumps the OEM revision, so the kernel accepts the table as an upgrade.
3. It fixes the one line that doesn't recompile (`Name (_IRC, 0x00)` becomes a `Method`).

The script decompiles with the SSDTs as externals and recompiles with optimisations off (`-oa`). An unpatched round trip comes out within 67 bytes of the original.

```sh
sudo apt install acpica-tools
sudo sh dsdt/install.sh        # backs up the current initrd as *.pre-pubsfix
sudo reboot
lsusb                          # external devices are listed
dmesg | grep -i 'table upgrade'   # (as root) shows the DSDT override
```

Linux will still report `PUBS` as unused and the controllers as D3hot (`resource_in_use=0`). That is cosmetic: the supply is no longer cut. The trade-off is that Linux can never switch off the USB port supply, which costs negligible power.

To remove it, run `sudo sh dsdt/uninstall.sh`. If the system fails to boot, edit the GRUB entry and point `initrd` at the `.pre-pubsfix` image, then run `uninstall.sh`.

### BIOS updates

The override is purely an OS-side change: nothing is flashed, and the firmware itself is untouched. But at every boot, the kernel replaces the firmware's DSDT with the patched copy, which is a snapshot of the **current** BIOS's table under the same OEM IDs. A BIOS update ships a new DSDT that matches its own SSDTs, SMM handlers and EC firmware. If the old snapshot were still loaded after an update, one of two things would happen. The kernel might ignore it, so the fix is lost; that's harmless. Or it might keep substituting it, so the old ACPI code runs against the new firmware, which could break power, thermal or EC behaviour in subtle ways. So:

1. `sudo sh dsdt/uninstall.sh` and reboot.
2. Update the BIOS.
3. Check whether the USB problem still exists.
4. If it does, `sudo sh dsdt/install.sh` again. It rebuilds the patch from the **new** firmware's own tables.

Kernel and distribution upgrades need no action. The initramfs hook (`/etc/initramfs-tools/hooks/acpi_override`) includes the override in every rebuilt initrd.

## License

MIT. See [LICENSE](LICENSE).
