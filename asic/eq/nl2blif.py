#!/usr/bin/env python3
"""nl2blif.py lib.gz netlist.v out.blif [mode] : own netlist reader. Turns a mapped netlist into its combinational core for ABC cec.
PIs: top inputs, flop Q, SRAM DOUT. POs: per flop D and clock enable (mode de) or next state EN?D:Q (mode ns), every SRAM input pin, top outputs.
Clocks are traced structurally: every flop / SRAM clock pin must end at port clk through non-inverting buffers and at most one CG cell."""
import gzip, re, sys, itertools
lib, src, dst = sys.argv[1:4]; mode = sys.argv[4] if len(sys.argv) > 4 else 'de'
t = gzip.open(lib, 'rt').read(); parts = re.split(r'\n\s*cell\s*\(\s*"?(\w+)"?\s*\)\s*\{', t)
F = {}
for i in range(1, len(parts) - 1, 2):
    c, b = parts[i], parts[i + 1]; outs = {}; ins = []
    for m in re.finditer(r'\n\s*pin\s*\(\s*"?(\w+)"?\s*\)\s*\{(.*?)(?=\n\s*pin\s*\(|\Z)', b, re.S):
        d = re.search(r'direction\s*:\s*"?(\w+)', m[2]); f = re.search(r'\bfunction\s*:\s*"([^"]*)"', m[2])
        if d and d[1] == 'output' and f: outs[m[1]] = f[1]
        elif d and d[1] == 'input': ins.append(m[1])
    F[c] = (ins, outs)
for c, f in {'AND': 'A*B', 'OR': 'A+B', 'XOR': 'A^B', 'XNOR': "(A^B)'", 'NAND': "(A*B)'", 'NOR': "(A+B)'", 'NOT': "A'", 'BUF': 'A', 'ANDNOT': "A*B'", 'ORNOT': "A+B'"}.items(): F['$_%s_' % c] = (['A'] + (['B'] if 'B' in f else []), {'Y': f})
F['$_MUX_'] = (['A', 'B', 'S'], {'Y': "(S*B)+(S'*A)"})
def parse(e, env):          # recursive descent for liberty booleans: ! ' * & space + | ^ ()
    tok = re.findall(r"[A-Za-z_]\w*|[01]|[!'*&+|^()]", e); p = 0
    def orx():
        nonlocal p; v = xorx()
        while p < len(tok) and tok[p] in '+|': p += 1; w = xorx(); v = v | w
        return v
    def xorx():
        nonlocal p; v = andx()
        while p < len(tok) and tok[p] == '^': p += 1; w = andx(); v = v ^ w
        return v
    def andx():
        nonlocal p; v = un()
        while p < len(tok) and (tok[p] in '*&' or tok[p] in '!(' or re.match(r'\w', tok[p])):
            if tok[p] in '*&': p += 1
            w = un(); v = v & w
        return v
    def un():
        nonlocal p
        if tok[p] == '!': p += 1; return 1 - un()
        if tok[p] == '(': p += 1; v = orx(); assert tok[p] == ')'; p += 1
        elif tok[p] in '01': v = int(tok[p]); p += 1
        else: v = env[tok[p]]; p += 1
        while p < len(tok) and tok[p] == "'": v = 1 - v; p += 1
        return v
    v = orx(); assert p == len(tok), (e, tok[p:]); return v
TT = {}
def tt(c, o):
    if (c, o) not in TT:
        ins, outs = F[c]; use = [x for x in ins if re.search(r'\b%s\b' % x, outs[o])]
        TT[c, o] = use, [''.join(map(str, r)) for r in itertools.product((0, 1), repeat=len(use)) if parse(outs[o], dict(zip(use, r)))]
    return TT[c, o]
s = open(src).read(); s = s[s.index('module chip'):]
ports = {}
for d, r, names in re.findall(r'^\s*(input|output)\s+(\[\d+:\d+\]\s*)?([^;]*);', s, re.M):
    for n in names.split(','):
        n = n.strip()
        if r: a, b = map(int, re.findall(r'\d+', r)); ports.update({f'{n}[{i}]': d for i in range(min(a, b), max(a, b) + 1)})
        else: ports[n] = d
nets = {}
def nid(x):
    x = re.sub(r'\s+', '', x).replace('\\', '')
    if x in ("1'b0", "1'h0"): return '$0'
    if x in ("1'b1", "1'h1"): return '$1'
    return x
inst = {}; pat = re.compile(r'^\s*((?:\\\$_)?[A-Z][A-Za-z0-9_]*)\s+(\\\S+ |[A-Za-z_][\w$]*)\s*\((\s*\..*?)\);', re.M | re.S); pp = re.compile(r'\.(\\\S+ |[A-Za-z_]\w*)\s*\(\s*(\{.*?\}|\\\S+ (?:\s*\[\d+\])?|[^(){}]*?)\s*\)', re.S)
for m in pat.finditer(s):
    con = {}
    for p, n in pp.findall(m[3]):
        p = p.strip()
        if n.startswith('{'):
            b = []
            for x in n[1:-1].split(','):
                y = re.fullmatch(r"\s*(\d+)'b([01xz]+)\s*", x); b += ["1'b" + ('1' if z == '1' else '0') for z in y[2].rjust(int(y[1]), '0')] if y and int(y[1]) > 1 else [x]
            for k, x in enumerate(reversed(b)): con[f'{p}[{k}]'] = nid(x)
        elif n.strip(): con[p] = nid(n)
    for p in [p for p in con if re.fullmatch(r"\d+'b[01xz]+", con[p]) and int(con[p].split("'")[0]) > 1]:
        w, b = con.pop(p).split("'b"); b = b.rjust(int(w), b[0] if b[0] in 'xz' else '0')
        for k, x in enumerate(reversed(b)): con[f'{p}[{k}]'] = '$1' if x == '1' else '$0'
    inst[m[2].strip().lstrip('\\')] = (m[1].lstrip('\\'), con)
for l, r in re.findall(r'\bassign\s+(.+?)\s*=\s*(.+?);', s): inst['assign$' + l] = ('BUFX2', {'A': nid(r), 'Y': nid(l)})
drv = {}
for n, (c, con) in inst.items():
    if c.startswith('RM_'): outs = [p for p in con if p.startswith('A_DOUT')]
    elif c.startswith('DFF'): outs = ['Q']
    elif c.startswith('CGX'): outs = ['ECK']
    elif c in F: outs = [p for p in con if p in F[c][1]]
    else: raise SystemExit('unknown cell ' + c)
    for p in outs:
        if p in con: assert con[p] not in drv, ('two drivers', con[p]); drv[con[p]] = (n, p)
def root(net):              # -> (list of enable nets, inverted?) ending at port clk
    en = []; seen = 0
    while net != 'clk':
        n, p = drv[net]; c, con = inst[n]
        if c.startswith('CGX'): en.append(con['E']); net = con['CK']
        else: assert re.match(r'(BUFX|DLY)', c), ('clock path through', c, n); net = con['A']
        seen += 1; assert seen < 60
    return en
out = open(dst, 'w'); W = out.write; pi = [p for p, d in ports.items() if d == 'input' and p != 'clk']; po = []; body = []; q = lambda x: x.replace('=', '%').replace('#', '%'); nf = ns = ng = 0
def buf(a, b): body.append(f'.names {q(a)} {q(b)}\n1 1\n')
CLKP = re.compile(r'A_CLK$')
for n, (c, con) in sorted(inst.items()):
    if c.startswith('DFF'):
        nf += 1; pi.append('Q$' + n); buf('Q$' + n, con['Q']) if 'Q' in con else None; en = root(con['CK']); ng += bool(en); assert len(en) <= 1
        if mode == 'de': po += ['D$' + n, 'E$' + n]; buf(con['D'], 'D$' + n); buf(en[0] if en else '$1', 'E$' + n)
        else: po.append('N$' + n); body.append(f'.names {q(en[0]) if en else "$1"} {q(con["D"])} {q("Q$" + n)} {q("N$" + n)}\n11- 1\n0-1 1\n')
    elif c.startswith('RM_'):
        ns += 1; assert root(con['A_CLK']) == []
        for p, x in sorted(con.items()):
            if p.startswith('A_DOUT'): pi.append(f'S${n}/{p}'); buf(f'S${n}/{p}', x)
            elif p != 'A_CLK': po.append(f'S${n}/{p}'); body.append(f'.names {q(x)} {q("P$S$" + n + "/" + p)}\n1 1\n')
    elif c.startswith('CGX'): pass
    else:
        for o in F[c][1]:
            if o in con:
                use, on = tt(c, o); body.append('.names %s %s\n' % (' '.join(q(con[x]) for x in use), q(con[o])) + ''.join((r + ' 1\n') if use else '1\n' for r in on))
po = [('P$' + x if x.startswith('S$') else x) for x in po]
for p, d in ports.items():
    if d == 'output': po.append('O$' + p); buf(p, 'O$' + p)
W('.model chip\n.inputs ' + ' '.join(sorted(map(q, pi))) + '\n.outputs ' + ' '.join(sorted(map(q, po))) + '\n.names $0\n.names $1\n1\n'); W(''.join(body)); W('.end\n'); out.close()
print(f'{src}: {len(inst)} instances, {nf} flops ({ng} gated), {ns} SRAMs, {len(pi)} PIs, {len(po)} POs; every clock pin ends at port clk through buffers')
