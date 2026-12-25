#!/usr/bin/env python3
"""heat2.py cong.rpt die : overflow per 1/20 x 1/20 of the die, plus the net families involved"""
import re, sys, collections
t = open(sys.argv[1]).read(); D = float(sys.argv[2]); s = D / 20; g = collections.Counter(); lay = collections.Counter(); c = collections.Counter(); z = 0
for b in t.split('violation type')[1:]:
    m = re.search(r'bbox = \(([\d.]+), ([\d.]+)\)', b); k = int(re.search(r'congestion:(\d+)', b).group(1)); g[(int(float(m.group(1)) // s), int(float(m.group(2)) // s))] += k; lay[b.split('\n')[0].strip(': ')] += k
    z += k if 'capacity:0 ' in b else 0
    for n in set(re.findall(r'net:(\S+)', b)): c[re.sub(r'\d+', 'N', n.replace('\\', ''))] += 1
print(dict(lay), 'in blocked cells', z)
for y in range(19, -1, -1): print('%5d ' % (y * s) + ' '.join('%4s' % (g[(x, y)] or '.') for x in range(20)))
print(c.most_common(12))
