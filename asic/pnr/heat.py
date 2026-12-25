#!/usr/bin/env python3
"""heat.py cong.rpt die : 10x10 map of congested routing cells"""
import re, sys, collections
t = open(sys.argv[1]).read(); D = float(sys.argv[2]); s = D / 10
b = re.findall(r'bbox = \(([\d.]+), ([\d.]+)\)', t); g = collections.Counter((min(9, int(float(a) // s)), min(9, int(float(c) // s))) for a, c in b)
print(len(b), "congested cells")
for y in range(9, -1, -1): print(' '.join('%4d' % g[(x, y)] for x in range(10)))
