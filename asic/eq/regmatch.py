#!/usr/bin/env python3
"""regmatch.py a.blif b.blif a_out.blif b_out.blif : matches the flops whose names differ. Joint partition refinement by random simulation: flops of one class get the same random value,
the next-state signature splits classes. Only a guess: the proof is ABC's cec afterwards (register correspondence is inductive)."""
import sys, re, random, collections
W = 2048; MASK = (1 << W) - 1; random.seed(3)
def load(f):
    t = open(f).read().replace('\\\n', ' '); pi = re.search(r'\.inputs (.*)', t)[1].split(); po = re.search(r'\.outputs (.*)', t)[1].split(); g = {}
    for b in t[t.index('.names'):].split('.names ')[1:]:
        l = b.split('\n'); n = l[0].split(); g[n[-1]] = (n[:-1], [x.split()[0] if len(n) > 1 else '1' for x in l[1:] if x.strip() and not x.startswith('.')])
    order = []; seen = set(pi)
    for r in po:
        st = [(r, 0)]
        while st:
            x, k = st.pop()
            if x in seen and k == 0: continue
            if x not in g: seen.add(x); g[x] = ([], []); order.append(x); continue
            fi = g[x][0]
            if k < len(fi):
                st.append((x, k + 1))
                if fi[k] not in seen: st.append((fi[k], 0))
            elif x not in seen: seen.add(x); order.append(x)
    return t, pi, po, g, order
def sim(d, val):
    _, pi, po, g, order = d
    for x in order:
        fi, cubes = g[x]; r = 0
        for c in cubes:
            v = MASK
            for q, y in zip(c, fi):
                if q == '1': v &= val[y]
                elif q == '0': v &= ~val[y]
                if not v: break
            r |= v
        val[x] = r & MASK
    return val
A, B = load(sys.argv[1]), load(sys.argv[2]); pa, pb = set(A[1]), set(B[1]); com = pa & pb
print('inputs only a', len(pa - pb), 'only b', len(pb - pa), ' outputs that are not flops: only a', sorted(x for x in set(A[2]) - set(B[2]) if not x.startswith('N$'))[:8], 'only b', sorted(x for x in set(B[2]) - set(A[2]) if not x.startswith('N$'))[:8])
print('flop inputs only a, not _123_ style:', sorted(x for x in pa - pb if not re.match(r'Q\$_\d+_$', x))[:12], ' b:', sorted(x for x in pb - pa if not re.match(r'Q\$_\d+_$', x))[:12])
U = [(0, x) for x in A[1] if x not in com] + [(1, x) for x in B[1] if x not in com]; cl = {u: 0 for u in U}; nc = 1
for it in range(25):
    r = {x: random.getrandbits(W) for x in com}; cr = {}; vals = []
    for s, D in enumerate((A, B)):
        v = dict(r)
        for x in D[1]:
            if x not in com: v[x] = cr.setdefault(cl[s, x], random.getrandbits(W))
        vals.append(sim(D, v))
    key = {u: (cl[u], vals[u[0]]['N$' + u[1][2:]]) for u in U}; ids = {}; cl = {u: ids.setdefault(key[u], len(ids)) for u in U}
    done = len(ids) == nc and it > 2; nc = len(ids); print('round', it, 'classes', nc, flush=True)
    if done: break
bad = sum(vals[0][p] != vals[1][p] for p in set(A[2]) & set(B[2])); print('common outputs that differ in the last simulation:', bad)
M = collections.defaultdict(lambda: ([], []))
for u in U: M[cl[u]][u[0]].append(u[1])
print('class shapes (a,b):', collections.Counter((len(x), len(y)) for x, y in M.values()))
ren = [{}, {}]
for k, (x, y) in M.items():
    for s, l in enumerate((x, y)):
        for q in l: ren[s][q] = k
for s, (D, o) in enumerate(((A, sys.argv[3]), (B, sys.argv[4]))):
    t, pi, po, g, order = D; one = {}; drop = set()       # one representative input per class; every further flop of the class becomes a buffer of it and keeps its own output
    w = open(o, 'w'); npi = sorted({('Q$class%d' % ren[s][x]) if x in ren[s] else x for x in pi} | {'Q$class%d' % k for k in M}); npo = {}; extra = []; cnt = collections.Counter()
    for x in pi:
        if x in ren[s]: extra.append('.names Q$class%d %s\n1 1\n' % (ren[s][x], x))
    for p in po:
        q = 'Q$' + p[2:]
        if p.startswith('N$') and q in ren[s]:
            k = ren[s][q]
            if not M[k][0] or not M[k][1]: npo[p] = None; print('no partner:', q, 'support of next state', len(g[p][0])); continue
            n = cnt[k]; cnt[k] += 1; npo[p] = 'N$class%d$%d' % (k, n)
    mx = {k: max(len(x), len(y)) for k, (x, y) in M.items() if x and y}
    for k, m in mx.items():
        have = M[k][s]
        for n in range(len(have), m):
            if have: extra.append('.names N$class%d$0 N$class%d$%d\n1 1\n' % (k, k, n))
            else: extra.append('.names N$class%d$%d\n' % (k, n))
    allpo = [npo.get(p, p) for p in po if npo.get(p, p)] + ['N$class%d$%d' % (k, n) for k, m in mx.items() for n in range(len(M[k][s]), m)]
    body = t[t.index('.names'):t.rindex('.end')]
    for p, q in npo.items():
        if q: extra.append('.names %s %s\n1 1\n' % (p, q))
    w.write('.model m\n.inputs ' + ' '.join(npi) + '\n.outputs ' + ' '.join(sorted(allpo)) + '\n' + body + ''.join(extra) + '.end\n'); w.close()
