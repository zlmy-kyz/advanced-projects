#!/usr/bin/env python3
"""mkcells.py lib.gz used_cells.v out.v : zero-delay functional models of the cells a netlist uses, taken from the Liberty function strings"""
import gzip, re, sys
t = gzip.open(sys.argv[1], 'rt').read(); used = set(re.findall(r'^\s*([A-Z][A-Z0-9]*) (?:\\\S+|\w+)\s*\(', open(sys.argv[2]).read(), re.M))
parts = re.split(r'\n\s*cell\s*\(\s*"?(\w+)"?\s*\)\s*\{', t); L = {parts[i]: parts[i+1] for i in range(1, len(parts)-1, 2)}; out = []
for c in sorted(used & set(L)):
    b = L[c]; pins = {}
    for m in re.finditer(r'\n\s*pin\s*\(\s*"?(\w+)"?\s*\)\s*\{(.*?)(?=\n\s*pin\s*\(|\Z)', b, re.S):
        d = re.search(r'direction\s*:\s*"?(\w+)', m[2]); f = re.search(r'\bfunction\s*:\s*"([^"]*)"', m[2]); pins[m[1]] = (d[1] if d else 'input', f[1] if f else None)
    pins = {k: v for k, v in pins.items() if v[0] in ('input', 'output')}
    s = "module %s (%s);\n" % (c, ", ".join(("input " if d == 'input' else "output ") + p for p, (d, f) in pins.items()))
    if c.startswith("DFFQ"): s += "  reg q; always @(posedge CK) q <= D; assign Q = q;\n"
    elif c.startswith("CGX"): s += "  reg q; always @* if (!CK) q = E; assign ECK = CK & q;\n"
    else:
        for p, (d, f) in pins.items():
            if d == 'output':
                assert f is not None, (c, p); g = re.sub(r"\(([^()]*)\)'", r"(~(\1))", f); g = re.sub(r"(\w+)'", r"(~\1)", g).replace('!', '~').replace('*', '&').replace('+', '|'); g = re.sub(r"(\w|\)) +(?=[\w(~])", r"\1 & ", g); s += "  assign %s = %s;\n" % (p, {'1': "1'b1", '0': "1'b0"}.get(g.strip(), g))
    out.append(s + "endmodule\n")
open(sys.argv[3], 'w').write("/* verilator lint_off DECLFILENAME */\n" + "\n".join(out)); print(len(out), "cell models; not in library:", sorted(used - set(L))[:8])
