# hold_list.py hold.txt eco.txt [margin]: from the endpoint list of 46_ocv (slack per corner with derate, setup slack) to 'hold' lines for eco.tcl.
# The smallest cell that covers the gap in all three corners; gains measured in front of a flop (slew 0.05, the worst case), 5 % derated
import sys, collections
G = [("BUFX2", (.120, .078, .055)), ("DLY1X2", (.217, .138, .093)), ("DLY1X2 BUFX2", (.337, .216, .146)), ("DLY1X2 DLY1X2", (.434, .276, .186))]
mg = float(sys.argv[3]) if len(sys.argv) > 3 else 0.02
n = collections.Counter(); out = []
for l in open(sys.argv[1]):
    w = l.split(); s = [None if x == "-" else float(x) for x in w[1:5]]
    need = [mg - x if x is not None else 0 for x in s[:3]]
    if max(need) <= 0.005: continue                      # already within 5 ps of the margin
    for c, g in G:
        if all(a <= b for a, b in zip(need, g)): break
    else: print("no cell is slow enough for", l.strip())
    if s[3] is not None and s[3] < 1.0: print("little setup slack:", l.strip())
    n[c] += 1; out.append(f"hold {w[0]} {c}\n")
open(sys.argv[2], "w", newline="\n").writelines(out); print(len(out), "endpoints", dict(n))
