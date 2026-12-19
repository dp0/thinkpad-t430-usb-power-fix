# ThinkPad T430: external USB ports have no power under Linux

On a ThinkPad T430, all external USB ports can lose their 5 V supply the moment the Linux kernel starts. The BIOS sees USB devices, so they are listed in the F12 boot menu, and a phone charges during POST. As soon as the kernel takes over, the power drops and nothing ever enumerates.

This repo documents the diagnosis and provides a small ACPI table (SSDT) overlay that fixes it at the source. A runtime workaround is included as a fallback.

> **Status:** the root cause and the runtime workaround are verified on real hardware. The SSDT overlay compiles cleanly and matches the kernel code paths, but **it has not yet been tested on hardware**. This note will be updated.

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

At boot, `PUBS._STA` returns 0. Linux therefore infers that the controllers' ACPI power state is **D3hot**, although the PCI devices are actually in **D0**, and it records `PUBS` as off with a reference count of 0. The PCI devices are already in D0, so there is never a D3→D0 transition, and **nothing ever calls `PUBS._ON`**. The ports stay unpowered.

You can confirm this on an affected system:

```sh
cat /sys/bus/acpi/devices/LNXPOWER:00/path              # \_SB_.PCI0.LPC_.EC__.PUBS
cat /sys/bus/acpi/devices/LNXPOWER:00/resource_in_use   # 0 = ports unpowered
grep . /sys/bus/acpi/devices/*/power_state 2>/dev/null   # EHC1/EHC2/XHCI show D3hot
cat /sys/bus/pci/devices/0000:00:1d.0/power_state       # ...but PCI says D0
```

Rebinding `ehci-pci` does not help, because no PCI power transition happens. Forcing one does help: runtime-suspend an idle controller, then resume it. Linux then calls `PUBS._ON`, `resource_in_use` becomes 1, and the 5 V returns.

A similar `PUBS` problem on the T430 was reported and fixed in 2013 (Linux 3.9, commit [b5d667eb392e](https://git.kernel.org/linus/b5d667eb392ed901fc7ae76869c7a130559e193c), discussed on [LKML](https://lists.openwall.net/linux-kernel/2013/02/22/505)). This appears to be a different trigger on the same weak spot: here `_STA` reads 0 at scan time. No kernel parameter controls this behaviour.

## Fix: SSDT overlay (recommended)

`ssdt/pubsfix.asl` adds one device whose `_INI` turns `PUBS` on during ACPI initialisation, before Linux reads its state:

```asl
DefinitionBlock ("", "SSDT", 2, "HACK", "PUBSFIX", 0x00000001)
{
    External (\_SB.PCI0.LPC.EC.PUBS._ON, MethodObj)
    Device (\_SB.PUBF)
    {
        Name (_HID, "PUBF0001")
        Method (_INI, 0, NotSerialized)
        {
            \_SB.PCI0.LPC.EC.PUBS._ON ()
        }
    }
}
```

Linux then sees `PUBS` as on, infers D0 for the controllers, and holds a reference on `PUBS` itself. That covers boot, suspend/resume, and both USB 3.0 Mode settings, without patching the DSDT.

Install it on Debian/Ubuntu (uses initramfs-tools; needs `CONFIG_ACPI_TABLE_UPGRADE=y`, which is the default on Debian):

```sh
sudo apt install acpica-tools          # only needed to rebuild the .aml
cd ssdt && iasl pubsfix.asl            # optional: rebuild pubsfix.aml from source
sudo sh install.sh                     # backs up the current initrd as *.pre-pubsfix
sudo reboot
```

Check that it worked:

```sh
cat /sys/bus/acpi/devices/LNXPOWER:00/resource_in_use   # expect 1
lsusb                                                    # external devices listed
```

To remove it, run `sudo sh ssdt/uninstall.sh`. If the system fails to boot, edit the GRUB entry and point `initrd` at the `.pre-pubsfix` image.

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

- **BIOS update.** 2.53 is old; the last release is 2.82 (G1ETC2WW), with EC 1.14. No changelog entry mentions USB port power, but flashing also reloads the EC.
- **Report upstream.** If you hit this, a report to linux-acpi with the DSDT and a `dyndbg="file drivers/acpi/power.c +p"` boot log would help.

## License

MIT. See [LICENSE](LICENSE).
