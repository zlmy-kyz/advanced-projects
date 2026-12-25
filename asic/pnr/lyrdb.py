#!/usr/bin/env python3
"""lyrdb.py file.lyrdb [rule]: count violations per rule; with a rule, print bounding boxes"""
import sys, re, collections, xml.etree.ElementTree as E
r = E.parse(sys.argv[1]).getroot(); c = collections.Counter(); L = []
for i in r.iter('item'):
    n = i.find('category').text.strip("'"); c[n] += 1; v = i.find('values').find('value').text; p = [tuple(map(float, x)) for x in re.findall(r'(-?[\d.]+),(-?[\d.]+)', v)]
    L.append((n, i.find('cell').text, min(a for a, b in p), min(b for a, b in p), max(a for a, b in p), max(b for a, b in p)))
print(dict(c) or 'clean')
if len(sys.argv) > 2:
    for x in [x for x in L if x[0] == sys.argv[2]][:int(sys.argv[3]) if len(sys.argv) > 3 else 20]: print("%s %s x %.1f..%.1f y %.1f..%.1f" % x)
