#!/usr/bin/env python3
"""Patch a decompiled ThinkPad T430 DSDT so PUBS._OFF never cuts USB power.

Usage: patch_dsdt.py DSDT.dsl > DSDT-patched.dsl

Changes:
  1. Bump the OEM revision so the kernel accepts the table as an upgrade.
  2. Make \\_SB.PCI0.LPC.EC.PUBS._OFF a no-op (the kernel turns the
     unclaimed wakeup resource off during ACPI scan; this keeps 5V on).
  3. Fix the one decompile/recompile error on this DSDT:
     Name (_IRC, 0x00) -> Method (_IRC) returning 0 (iasl rejects the Name).
"""
import re
import sys

src = open(sys.argv[1]).read()

# 1. OEM revision bump (last argument of DefinitionBlock)
m = re.search(r'DefinitionBlock \(("[^"]*"), "DSDT", (\w+), ("[^"]*"), ("[^"]*"), (0x[0-9A-Fa-f]+)\)', src)
if not m:
    sys.exit("DefinitionBlock not found")
newrev = int(m.group(5), 16) + 1
src = src[:m.start(5)] + "0x%08X" % newrev + src[m.end(5):]

# 2. PUBS._OFF -> no-op
p = src.find("PowerResource (PUBS")
if p < 0:
    sys.exit("PowerResource PUBS not found")
o = src.find("Method (_OFF", p)
b = src.find("{", o)
depth, i = 0, b
while True:
    if src[i] == "{":
        depth += 1
    elif src[i] == "}":
        depth -= 1
        if depth == 0:
            break
    i += 1
indent = " " * (len(src[:o]) - len(src[:o].rstrip(" ")))
body = "{\n" + indent + "    // patched: never cut external USB 5V (see README)\n" + indent + "}"
src = src[:b] + body + src[i + 1:]

# 3. _IRC Name -> Method
src, n = re.subn(r'Name \(_IRC, (0x[0-9A-Fa-f]+|Zero|One)\)',
                 r'Method (_IRC, 0, NotSerialized) { Return (\1) }', src)

sys.stdout.write(src)
sys.stderr.write("OEM revision -> 0x%08X, PUBS._OFF emptied, _IRC fixes: %d\n" % (newrev, n))
