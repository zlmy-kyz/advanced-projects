#!/usr/bin/env python3
"""lvs_prep.py cells.cdl routed_pwr.v out_dir : make the schematic side comparable with what Magic extracts.
1. cells.cdl writes transistors as primitive devices (M..., D...); Magic writes them as subcircuit calls (X...). Same models, same parameters.
2. the cells have separate well pins VNW / VPW, tied to VDD / VSS by the tap cells in the layout. The routed Verilog does not mention them, so tie them here.
   If a tap were missing, the layout side would show a floating well and LVS would fail."""
import re, sys
cdl, v, o = sys.argv[1:4]
t = open(cdl).read(); t = re.sub(r"\n\+\s*", " ", t); out = []; well = set()
for l in t.split("\n"):
    m = re.match(r"\.SUBCKT (\S+) (.*)", l)
    if m and "VNW" in m[2].split(): well.add(m[1])
    if re.match(r"M\S+ ", l): l = "X" + re.sub(r"\bm=1\b ", "", l)
    elif re.match(r"D\S+ ", l): l = "X" + re.sub(r"\bm=1\b | a=\S+| p=\S+", "", l)      # Magic gives w and l only
    out.append(l)
open(o + "/cells.spice", "w").write("\n".join(out))
s = open(v).read(); n = 0
def fix(m):
    global n
    if m[1] not in well: return m[0]
    n += 1; return m[1] + " " + m[2] + "(.VNW(VDD), .VPW(VSS), " + m[3]
s = re.sub(r"^\s*([A-Z][A-Z0-9]*) (\\\S+\s+|\S+\s+)\(\s*(\.)", lambda m: " " + fix(m), s, flags=re.M)
s, k = re.subn(r"^\s*(FILLER\d+|WELLTAP) [^;]*;\n", "", s, flags=re.M)     # no devices inside, Magic drops them too
open(o + "/sch.v", "w").write(s); print("filler and tap instances left out:", k)
print("cells with wells tied:", n)
