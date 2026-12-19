# ThinkPad T430: external USB ports have no power under Linux

On a ThinkPad T430, all external USB ports can lose their 5 V supply the moment the Linux kernel starts. The BIOS sees USB devices, so they are listed in the F12 boot menu, and a phone charges during POST. As soon as the kernel takes over, the power drops and nothing ever enumerates.

This repo documents the diagnosis and provides a small ACPI table (SSDT) overlay that fixes it at the source. A runtime workaround is included as a fallback.

> **Status:** fixed and verified on real hardware with the **DSDT patch** (`dsdt/`). The ports have power from boot, and devices enumerate normally on xHCI. The SSDT-only approach (`ssdt/`) does **not** work; see below for why.

## Symptoms

- No external USB device appears in `lsusb` or `dmesg`, in any port, on either the xHCI or EHCI controller. Internal USB devices (Bluetooth, smart card reader) still work.
- A phone charges at the BIOS/POST screen and stops charging just after GRUB, before the initramfs prompt.
- The F12 boot menu lists USB drives normally.
- Changing the BIOS USB options makes no difference: USB 3.0 Mode (Auto, Enabled or Disabled), Always On USB, and I/O Port Access → USB Port are all fine.
- Blacklisting the USB host drivers (`modprobe.blacklist=ehci_pci,xhci_pci`) does **not** stop the power loss.
- Booting with **`acpi=off` makes everything work**, so the cause is in ACPI.

Tested on: T430 (2349), BIOS G1ET93WW 2.53, EC 1.10, Debian 13, kernel 6.12. Replacing the CMOS coin cell and doing a full power drain didn't help.

## Root cause

The T430 DSDT defines an ACPI power resource for the USB port supply, which the embedded controller switches through bit `HUBS`:

```
\_SB.PCI0.LPC.EC.PUBS
    _STA -> returns EC.HUBS
    _ON  -> EC.HUBS = 1
    _OFF -> EC.HUBS = 0
```

`PUBS` is the only entry in `_PR0`/`_PR1`/`_PR2`/`_PRW` of all three USB controllers (`XHCI`, `EHC1`, `EHC2`).

At boot, the firmware leaves `PUBS` on (`_STA` returns 1). During the ACPI namespace scan, Linux processes each USB controller's `_PRW` (wakeup) package. In `acpi_power_wakeup_list_init()` (drivers/acpi/power.c), it **turns off any wakeup power resource that is on but has no references yet**. Nothing has claimed `PUBS` at that point, so `_OFF` runs and the 5 V is cut. Moments later the controllers' initial power state is inferred from their `_PR0` list (still `PUBS`, now off), so they are recorded as **D3hot** even though PCI has them in **D0**. No D3→D0 transition ever happens, so **nothing calls `PUBS._ON` again**.

The trace from a boot with `dyndbg="file drivers/acpi/power.c +p; file drivers/acpi/device_pm.c +p"`:

```
0.1688  ACPI: \_SB_.PCI0.LPC_.EC__.PUBS: Power resource is on
0.1951  ACPI: \_SB_.PCI0.LPC_.EC__.PUBS: Power resource turned off
0.1977  ACPI: \_SB_.PCI0.XHCI: Initial power state: D3hot   (same for EHC1, EHC2)
```

You can confirm this on an affected system:

```sh
cat /sys/bus/acpi/devices/LNXPOWER:00/path              # \_SB_.PCI0.LPC_.EC__.PUBS
cat /sys/bus/acpi/devices/LNXPOWER:00/resource_in_use   # 0 = ports unpowered
grep . /sys/bus/acpi/devices/*/power_state 2>/dev/null   # EHC1/EHC2/XHCI show D3hot
cat /sys/bus/pci/devices/0000:00:1d.0/power_state       # ...but PCI says D0
```

Rebinding `ehci-pci` does not help, because no PCI power transition happens. Forcing one does help: runtime-suspend an idle controller, then resume it. Linux then calls `PUBS._ON`, `resource_in_use` becomes 1, and the 5 V returns.

A similar `PUBS` problem on the T430 was reported and fixed in 2013 (Linux 3.9, commit [b5d667eb392e](https://git.kernel.org/linus/b5d667eb392ed901fc7ae76869c7a130559e193c), discussed on [LKML](https://lists.openwall.net/linux-kernel/2013/02/22/505)). This appears to be a different trigger on the same weak spot: here `_STA` reads 0 at scan time. No kernel parameter controls this behaviour.

## Fix: patched DSDT (recommended, verified)

`dsdt/install.sh` builds a patched DSDT **from your own machine's firmware tables**, so no Lenovo code is distributed here. It loads the table through the initramfs (the kernel's [ACPI table upgrade](https://docs.kernel.org/admin-guide/acpi/initrd_table_override.html) mechanism; needs `CONFIG_ACPI_TABLE_UPGRADE=y`, which is the default on Debian). `dsdt/patch_dsdt.py` makes three changes:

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

The kernel will still report `PUBS` as unused and the controllers as D3hot (`resource_in_use=0`). That is cosmetic: the supply is no longer cut. The trade-off is that Linux can never switch off the USB port supply, which costs negligible power.

### BIOS updates

The override is purely an OS-side change: nothing is flashed, and the firmware itself is untouched. But at every boot, the kernel replaces the firmware's DSDT with the patched copy, which is a snapshot of the **current** BIOS's table under the same OEM IDs. A BIOS update ships a new DSDT that matches its own SSDTs, SMM handlers and EC firmware. If the old snapshot were still loaded after an update, one of two things would happen. The kernel might ignore it, so the fix is lost; that's harmless. Or it might keep substituting it, so the old ACPI code runs against the new firmware, which could break power, thermal or EC behaviour in subtle ways. So:

1. `sudo sh dsdt/uninstall.sh` and reboot.
2. Update the BIOS.
3. Check whether the USB problem still exists.
4. If it does, `sudo sh dsdt/install.sh` again. It rebuilds the patch from the **new** firmware's own tables.

Kernel and distribution upgrades need no action. The initramfs hook includes the override in every rebuilt initrd.

`ssdt/` and `dsdt/` share the same hook and archive (`/etc/initramfs-tools/hooks/acpi_override`, `/etc/initramfs-tools/acpi_override.cpio`), so installing one replaces the other, and either `uninstall.sh` removes whichever is installed.

If the system fails to boot, edit the GRUB entry and point `initrd` at the `.pre-pubsfix` image, then run `uninstall.sh`.

## Why an SSDT overlay is not enough

`ssdt/pubsfix.asl` adds a device whose `_INI` calls `PUBS._ON`. It loads and runs, so `PUBS` is on when Linux first reads it. But `acpi_power_wakeup_list_init()` switches it off again during the scan, before any device takes a reference, and no SSDT object can take a reference early enough. It's kept here for reference only.

## Fallback: runtime workaround

`workaround/` contains a script that cycles the idle EHCI controller (00:1d.0) through runtime suspend and resume to turn `PUBS` back on. It comes with a systemd unit that runs it at boot and a `system-sleep` hook that runs it after resume.

```sh
sudo install -m755 workaround/t430-usb-power.sh /usr/local/sbin/
sudo install -m644 workaround/t430-usb-power.service /etc/systemd/system/
sudo install -m755 workaround/t430-usb-power-resume /usr/lib/systemd/system-sleep/
sudo systemctl daemon-reload && sudo systemctl enable --now t430-usb-power.service
```

Devices that were already plugged in may need replugging after it runs.

## Other things to try

- **Why it worked before:** on one earlier boot of the same kernel, the ports worked. What differed in the firmware state at that boot is unknown.

- **BIOS update.** 2.53 is old; the last release is 2.82 (G1ETC2WW), with EC 1.14. No changelog entry mentions USB port power, but flashing also reloads the EC.
- **Report upstream.** If you hit this, a report to linux-acpi with the DSDT and a `dyndbg="file drivers/acpi/power.c +p"` boot log would help.

## License

MIT. See [LICENSE](LICENSE).
