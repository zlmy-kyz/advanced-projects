#!/usr/bin/env python3
"""粗略的时序估计：读 Yosys 展平后的网表，用 7 系列 -1 的典型单元延时和"按扇出估计"的线延时算最长路径。
没有布局布线，只用来找出哪类路径最长，数值不能当 Fmax 用（以 Vivado 为准）。
   先跑：python scripts/yosys_check.py --flat   再跑：python scripts/est_timing.py [-n 条数]"""
import json, math, sys, re, os, argparse
from collections import defaultdict
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ap = argparse.ArgumentParser(); ap.add_argument("-n", type=int, default=12); ap.add_argument("--json", default=os.path.join(ROOT, "build/syn/flat.json")); ap.add_argument("-v", action="store_true"); ap.add_argument("--to", default=""); ap.add_argument("--frm", default=""); a = ap.parse_args()
m = json.load(open(a.json))["modules"]; top = next(v for k, v in m.items() if v.get("attributes", {}).get("top") or k == "soc")
cells = top["cells"]; name = {}
for n, v in sorted(top["netnames"].items(), key=lambda kv: (kv[1].get("hide_name", 0), len(kv[0]))):
    for i, b in enumerate(v["bits"]):
        if isinstance(b, int) and (b not in name) and not v.get("hide_name"): name[b] = f"{n}[{i}]" if len(v["bits"]) > 1 else n
drv = {}; fan = defaultdict(int)
SEQ_OUT = {"FDRE": .518, "FDSE": .518, "FDCE": .518, "RAMB36E1": 2.454, "RAMB18E1": 2.454, "SRL16E": 1.6, "SRLC32E": 1.6, "DSP48E1": .9}
LOG = {}
for cn, c in cells.items():
    t = c["type"]; LOG[t] = LOG.get(t, 0) + 1
    for p, d in c["port_directions"].items():
        for i, b in enumerate(c["connections"][p]):
            if not isinstance(b, int): continue
            if d == "output": drv[b] = (cn, p, i)
            else: fan[b] += 1
def net(b): return min(0.42 + 0.16 * math.log2(max(fan[b], 1)), 1.8)
arr = {}; prev = {}
def arcs(cn, p, i):
    """输出脚依赖哪些输入，返回 [(输入bit, 单元延时, 线延时系数)]"""
    c = cells[cn]; t = c["type"]; C = c["connections"]; r = []
    if t.startswith("LUT") or t == "INV":
        for q in C:
            if q[0] == "I": r += [(b, .124, 1) for b in C[q]]
    elif t in ("MUXF7", "MUXF8"):
        r += [(C["I0"][0], .21, 0), (C["I1"][0], .21, 0), (C["S"][0], .3, 1)]
    elif t == "CARRY4":
        for j in range(i + 1): r += [(C["S"][j], .4 + .03 * (i - j), 0.0 if p == "O" else 0.0), (C["DI"][j], .45, 1 if j == 0 else .8)]
        r += [(C["CI"][0], .117 if p == "CO" else .33, 0), (C["CYINIT"][0], .58, 1)]
    elif t in ("RAM32M", "RAM64M", "RAM32X1D", "RAM64X1D", "RAM128X1D", "RAM256X1S"):
        port = {"DOA": "ADDRA", "DOB": "ADDRB", "DOC": "ADDRC", "DOD": "ADDRD", "SPO": "A", "DPO": "DPRA"}.get(p)
        r += [(b, .15, 1) for q in C if (port and q.startswith(port)) for b in C[q]]
    elif t == "DSP48E1":
        for q in ("A", "B", "C", "D"): r += [(b, 3.8, 1) for b in C.get(q, [])]
        r += [(b, 1.3, 0) for b in C.get("PCIN", [])[:1]]
    return [(b, d, k) for b, d, k in r if isinstance(b, int)]
def dsp_comb(c): P = c["parameters"]; g = lambda k: int(str(P.get(k, "0")), 2) if set(str(P.get(k, "0"))) <= {"0", "1"} else int(P.get(k, 0)); return g("PREG") == 0 and g("MREG") == 0
sys.setrecursionlimit(100000)
def at(b):
    if b in arr: return arr[b]
    arr[b] = 0.0; d = drv.get(b)
    if d is None: return 0.0
    cn, p, i = d; t = cells[cn]["type"]
    if t in SEQ_OUT and not (t == "DSP48E1" and dsp_comb(cells[cn])): arr[b] = SEQ_OUT[t]; return arr[b]
    best = 0
    for ib, dl, k in arcs(cn, p, i):
        v = at(ib) + net(ib) * k + dl
        if v > best: best = v; prev[b] = ib
    arr[b] = best; return best
ends = []
SETUP = {"FDRE": .05, "FDSE": .05, "FDCE": .05, "RAMB36E1": .57, "RAMB18E1": .57, "SRL16E": .2, "RAM32M": .3, "RAM64M": .3, "DSP48E1": .4}
for cn, c in cells.items():
    t = c["type"]
    if t not in SETUP: continue
    if t == "DSP48E1" and dsp_comb(c): continue
    for p, d in c["port_directions"].items():
        if d == "output" or p in ("C", "CLK", "WCLK", "CLKARDCLK", "CLKBWRCLK"): continue
        if t.startswith("RAM") and t.endswith("M") and p.startswith("ADDR") and p != "ADDRD": continue
        for b in c["connections"][p]:
            if isinstance(b, int): ends.append((at(b) + net(b) + SETUP[t] + (.3 if p in ("CE", "R") else 0), b, cn, p))
ends.sort(reverse=True, key=lambda e: e[0])
def path(b):
    r = [b]
    while b in prev: b = prev[b]; r.append(b)
    return r[::-1]
strip = lambda s: re.sub(r"\[\d+\]", "", re.sub(r"\[\d+\]$", "", s))
seen = set(); k = 0
for v, b, cn, p in ends:
    ph = path(b); c = cells[cn]; q = c["connections"].get("Q", [None])[0]; en = name.get(q) or (c["type"] + "." + p + " " + cn[-30:])
    st = name.get(ph[0], "?"); sd = drv.get(ph[0]); st = st if st != "?" else (cells[sd[0]]["type"] if sd else "?")
    if a.to not in en or a.frm not in st: continue
    key = (strip(st), strip(en))
    if key in seen: continue
    seen.add(key); k += 1
    lv = sum(1 for x in ph if x in drv and cells[drv[x][0]]["type"].startswith("LUT"))
    print(f"{v:6.2f} ns  LUT {lv:2d} 级   {st}  →  {en} ({p})")
    if a.v:
        for x in ph:
            d = drv.get(x); print("       %6.2f  %-9s 扇出 %-4d %s" % (at(x), cells[d[0]]["type"] if d else "-", fan[x], name.get(x, "")))
    if k >= a.n: break
