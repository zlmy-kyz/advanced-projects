#!/usr/bin/env python3
"""lvs_top.py chip.spice sch.v [chip] : independent top-level comparison of the extracted layout with the routed netlist (netgen compares the cells).
Every instance and every net gets a colour from its surroundings; the colours are refined until nothing changes (partition refinement, the same idea as
netgen). If both sides then have the same colours and every class is a single element (or parallel copies with identical connections), the match is unique,
which proves that the two netlists are the same circuit."""
import re, sys, random, collections
M = (1 << 61) - 1
def read_spice(path, top):
    pins, inst, ports, cur = {}, [], [], None
    def logical():
        buf = ''
        for l in open(path):
            l = l.rstrip('\n')
            if l.startswith('+'): buf += ' ' + l[1:]
            else:
                if buf: yield buf
                buf = l
        yield buf
    for l in logical():
        w = l.split()
        if not w: continue
        if w[0] == '.subckt': cur = w[1]; pins[cur] = w[2:]
        elif w[0] == '.ends': cur = None
        elif cur == top and w[0][0] == 'X': inst.append((w[0], w[-1], w[1:-1]))
    out = []
    for n, c, nets in inst:
        assert len(nets) == len(pins[c]), (n, c, len(nets), len(pins[c]))
        out.append((n, c, [(norm(p), t) for p, t in zip(pins[c], nets)]))
    return out, pins[top]
def norm(p):
    p = p.replace('\\', '').rstrip('!')          # the SRAM layout calls its supplies VDD! etc.
    if p == 'sub': return 'VPW'
    if p.startswith('w_n'): return 'VNW'
    return p
def read_verilog(path, top):
    t = open(path).read(); t = t[t.index('module ' + top):]
    hdr = t[t.index('(') + 1:t.index(');')]
    ports = [x.strip().replace('\\', '') for x in hdr.replace('\n', ' ').split(',')]
    rng = {}
    for d, a, b, n in re.findall(r'\b(input|output|inout)\s+\[(\d+):(\d+)\]\s+(\S+?)\s*;', t): rng[n] = [f'{n}[{i}]' for i in range(min(int(a), int(b)), max(int(a), int(b)) + 1)]
    ports = [q for p in ports for q in rng.get(p, [p])]
    out = []; alias = {}
    for l, r in re.findall(r'\bassign\s+(\S+)\s*=\s*(\S+?)\s*;', t): alias[l.replace('\\', '')] = r.replace('\\', '')
    for m in re.finditer(r'^\s*([A-Z][A-Za-z0-9_]*)\s+(\\\S+ |[A-Za-z_][\w$]*)\s*\((\s*\..*?)\);', t, re.M | re.S):
        c, n, body = m[1], m[2].strip(), m[3]
        con = []
        for p, net in re.findall(r'\.(\\\S+ |[A-Za-z_]\w*)\s*\(\s*(\{.*?\}|\\\S+ (?:\[\d+\])?|[^(){}]*?)\s*\)', body, re.S):
            p = p.strip()
            if net.startswith('{'):
                bits = [b.strip() for b in net[1:-1].replace('\n', ' ').split(',')]
                for k, b in enumerate(reversed(bits)): con.append((f'{p}[{k}]', b))
            else: con.append((p, net))
        out.append((n, c, [(norm(p), re.sub(r'\s+', '', x).replace('\\', '')) for p, x in con]))
    if alias: out = [(n, c, [(p, alias.get(x, x)) for p, x in con]) for n, c, con in out]
    return out, ports
R = {}
def h(x):
    v = R.get(x)
    if v is None: v = R[x] = random.Random(repr(x)).getrandbits(60) | 1
    return v
def mix(a): a = (a ^ (a >> 31)) * 0x9E3779B97F4A7C15 % M; return (a ^ (a >> 29)) * 0xBF58476D1CE4E5B9 % M
class G:
    def __init__(s, inst, ports):
        s.inst = inst; ids = {}
        s.con = [[(h(p), ids.setdefault(x, len(ids))) for p, x in con if x != ''] for _, _, con in inst]
        s.names = list(ids); s.cell = [h(c) for _, c, _ in inst]; s.nc = [1] * len(ids)
        for p in ports:
            if p in ids: s.nc[ids[p]] = h('port ' + p)
        s.ic = s.cell[:]; s.noport = [p for p in ports if p not in ids]
    def step(s):
        nc = s.nc; s.ic = [mix(c * 3 + sum(p * nc[n] % M for p, n in con)) for c, con in zip(s.cell, s.con)]
        a = [mix(x) for x in nc]
        for c, con in zip(s.ic, s.con):
            for p, n in con: a[n] += p * c % M
        s.nc = [mix(x % M) for x in a]
    def classes(s): return len(set(s.ic)), len(set(s.nc))
top = sys.argv[3] if len(sys.argv) > 3 else 'chip'
drop = re.compile(r'^(FILLER\d+|WELLTAP)$')
a, pa = read_spice(sys.argv[1], top); b, pb = read_verilog(sys.argv[2], top)
pl = {}; pv = {}
for _, c, con in a: pl.setdefault(c, set()).update(p for p, _ in con)
for _, c, con in b: pv.setdefault(c, set()).update(p for p, x in con)
print('cell types: layout', len(pl), 'netlist', len(pv), 'only layout', sorted(set(pl) - set(pv)), 'only netlist', sorted(set(pv) - set(pl)))
diff = {c: (sorted(pl[c] - pv[c])[:6], sorted(pv[c] - pl[c])[:6]) for c in pl if c in pv and pl[c] != pv[c]}
print('cells with different pin sets:', len(diff), dict(list(diff.items())[:4]))
# an unconnected output is missing in the Verilog and a net with a single pin in the layout: give it its own net
b = [(n, c, con + [(p, f'~{n}/{p}') for p in sorted(pl.get(c, set()) - {q for q, x in con if x})]) for n, c, con in b] if not any(set(pv[c]) - set(pl.get(c, ())) for c in pv) else b
b = [(n, c, [(p, x) for p, x in con if x]) for n, c, con in b]; open_pins = sum(x.startswith('~') for _, _, con in b for _, x in con); print('open pins in the netlist:', open_pins)
a = [x for x in a if not drop.match(x[1])]; b = [x for x in b if not drop.match(x[1])]
ca = collections.Counter(c for _, c, _ in a); cb = collections.Counter(c for _, c, _ in b)
print('instances: layout', len(a), 'netlist', len(b), 'differing cell counts:', {k: (ca[k], cb[k]) for k in set(ca) | set(cb) if ca[k] != cb[k]})
print('ports: only layout', sorted(set(pa) - set(pb)), 'only netlist', sorted(set(pb) - set(pa)))
x, y = G(a, pa), G(b, pb); print('nets: layout', len(x.nc), 'netlist', len(y.nc))
last = None; still = 0
for it in range(600):
    x.step(); y.step(); c = x.classes(), y.classes(); still = still + 1 if c == last else 0
    if it % 10 == 0 or still == 3: print('round', it, 'classes (inst, net): layout', c[0], 'netlist', c[1], flush=True)
    if still == 3: break
    last = c
ok = True
for what, p, q in (('instances', x.ic, y.ic), ('nets', x.nc, y.nc)):
    p, q = collections.Counter(p), collections.Counter(q); d = sum(((p - q) + (q - p)).values()); ok &= d == 0
    print(what, 'without a partner:', d, ' classes with more than one member:', sum(v > 1 for v in p.values()))
# classes with several members are harmless when the members are parallel copies: same cell, same nets on every pin
def loose(g):
    k = collections.defaultdict(list)
    for i, c in enumerate(g.ic): k[c].append(i)
    bad = [v for v in k.values() if len(v) > 1 and len({tuple(sorted(g.con[i])) for i in v}) > 1]
    nk = collections.Counter(g.nc); return bad, sum(v for v in nk.values() if v > 1)
bad, amb = loose(x); print('symmetric instance groups that are not plain parallel copies:', len(bad), [(g.inst[v[0]][1], len(v)) for g in (x,) for v in bad[:8]], ' nets in symmetric groups:', amb)
print('RESULT:', 'same circuit, unique match' if ok and not bad and not amb else 'same colours, but symmetric groups remain (see above)' if ok else 'DIFFERENT')
