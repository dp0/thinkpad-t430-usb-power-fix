#!/usr/bin/env python3
"""Patch a decompiled ThinkPad T430 DSDT so PUBS._OFF never cuts USB power.

Usage: patch_dsdt.py DSDT.dsl > DSDT-patched.dsl
       patch_dsdt.py --check DSDT.dsl   exit 0 = unpatched, 3 = already patched

Changes:
  1. Bump the OEM revision so the kernel accepts the table as an upgrade
     (it only overrides when the new revision is strictly greater).
  2. Empty \\_SB.PCI0.LPC.EC.PUBS._OFF. During the ACPI scan the kernel
     turns off the unreferenced wakeup resource PUBS; this keeps 5V on.
  3. Fix the one decompile/recompile error seen on BIOS 2.53:
     Name (_IRC, 0x00) -> Method (_IRC) returning the same value.

Exits non-zero, writing nothing to stdout, if the expected structure isn't found.
"""
import re
import sys


def die(msg):
    sys.exit("patch_dsdt.py: " + msg)


def block_end(text, open_brace):
    """Index of the '}' matching the '{' at open_brace."""
    depth = 0
    for i in range(open_brace, len(text)):
        if text[i] == "{":
            depth += 1
        elif text[i] == "}":
            depth -= 1
            if depth == 0:
                return i
    die("unbalanced braces")


args = sys.argv[1:]
check = bool(args) and args[0] == "--check"
if check:
    args = args[1:]
if len(args) != 1:
    die("usage: patch_dsdt.py [--check] DSDT.dsl")
src = open(args[0]).read()

# 1. OEM revision bump (last argument of DefinitionBlock)
m = re.search(r'DefinitionBlock \("[^"]*", "DSDT", \w+, "[^"]*", "[^"]*", (0x[0-9A-Fa-f]+)\)', src)
if not m:
    die("DSDT DefinitionBlock not found")
newrev = int(m.group(1), 16) + 1
src = src[:m.start(1)] + "0x%08X" % newrev + src[m.end(1):]

# 2. PUBS._OFF -> no-op, searching only inside the PUBS PowerResource block
p = src.find("PowerResource (PUBS")
if p < 0:
    die("PowerResource PUBS not found: this firmware is not the one this fix is for")
pb = src.find("{", p)
if pb < 0:
    die("PUBS block has no body")
pe = block_end(src, pb)
o = src.find("Method (_OFF", pb, pe)
if o < 0:
    die("PUBS has no _OFF method")
ob = src.find("{", o, pe)
if ob < 0:
    die("PUBS._OFF has no body")
oe = block_end(src, ob)
if check:
    empty = src[ob + 1:oe].strip() == ""
    sys.stderr.write("patch_dsdt.py: PUBS._OFF is %s\n" % ("already patched (empty)" if empty else "original"))
    sys.exit(3 if empty else 0)
line_start = src.rfind("\n", 0, o) + 1
indent = src[line_start:o]
body = ("{\n" + indent + "    // patched: never cut external USB 5V "
        "(github.com/dp0/thinkpad-t430-usb-power-fix)\n" + indent + "}")
src = src[:ob] + body + src[oe + 1:]

# 3. _IRC Name -> Method (only needed if present)
src, n = re.subn(r'Name \(_IRC, (0x[0-9A-Fa-f]+|Zero|One)\)',
                 r'Method (_IRC, 0, NotSerialized) { Return (\1) }', src)
if n != 1:
    sys.stderr.write("patch_dsdt.py: note: %d _IRC fixes applied (expected 1 on BIOS 2.53)\n" % n)

sys.stdout.write(src)
sys.stderr.write("patch_dsdt.py: OEM revision -> 0x%08X, PUBS._OFF emptied, _IRC fixes: %d\n" % (newrev, n))
