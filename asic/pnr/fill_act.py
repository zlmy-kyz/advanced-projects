# active fill of our own. The PDK macro places 3.4 um squares on a fixed 5 um grid (46 % of the free area at best) and leaves every narrower gap empty: 33.7 % on this chip,
# AFil.g wants 35 %. Here the free area is cut into rectangles of up to 5 um. The macro's poly fill is taken out to make room: poly has 26 % without it, the rule asks for 15 %.
# mode=calc  klayout -b -r pnr/fill_act.py -rd mode=calc -rd i=in.gds -rd top=chip -rd dir=out/x/fa -rd part=0 -rd parts=4      (one process per part, any order)
# mode=join  ... -rd mode=join -rd i=in.gds -rd o=out.gds -rd top=chip -rd dir=out/x/fa -rd parts=4 [-rd target=36.0]            in.gds may contain the macro's fill
# distances (SG13G2_os_layout_rules.pdf 5.6): width 1.0-5.0, filler-filler 0.42 (0.50 here), Activ 0.42, GatPoly/Cont 1.1, TRANS 1.0, NWell/nBuLay edge 1.0 on both sides,
# PWell:block edge 1.5; a margin of 0.02 is added to the distances from real shapes
import pya, json
G = globals(); W = 200.0; e = 0.02; NEED = [(1, 0), (1, 20), (1, 23), (5, 0), (6, 0), (26, 0), (31, 0), (32, 0), (46, 21)]; l = pya.Layout()
if mode == "calc":
    q = pya.LoadLayoutOptions(); m = pya.LayerMap()
    for k, (a, b) in enumerate(NEED): m.map(pya.LayerInfo(a, b), k)
    q.set_layer_map(m, False); l.read(i, q)
else: l.read(i)
c = l.cell(top); D = lambda x: int(round(x / l.dbu)); bb = pya.Box(*json.load(open(dir + "/bbox.json"))) if mode == "calc" else c.bbox()
w = D(W); nx = -(-bb.width() // w); ny = -(-bb.height() // w); mg = D(8); sp = D(0.5); MIN, MAX = D(1.0), D(5.0); g = D(0.005); A = bb.area(); P = lambda x: 100.0 * x / A
def reg(a, b, box):
    k = l.find_layer(a, b); return pya.Region() if k is None else pya.Region(c.begin_shapes_rec_touching(k, box)).merged()
def split(n):
    k = max(1, -(-(n + sp) // (MAX + sp))); return k, (n - (k - 1) * sp) // k
def tiles(free, how):
    r = []
    for p in (free.sized(-(MIN // 2) + 1, 2).sized(MIN // 2 - 1, 2) & free).decompose_trapezoids_to_region(how).each():
        if not p.is_box(): continue
        b = p.bbox(); x0, y0 = b.left + (-b.left) % g, b.bottom + (-b.bottom) % g; w0, h0 = b.right - x0, b.top - y0
        if w0 < MIN or h0 < MIN: continue
        kx, tw = split(w0); ky, th = split(h0); tw -= tw % g; th -= th % g
        if tw < MIN or th < MIN: continue
        r += [pya.Box(x0 + u * (tw + sp), y0 + v * (th + sp), x0 + u * (tw + sp) + tw, y0 + v * (th + sp) + th) for u in range(kx) for v in range(ky)]
    r.sort(key=lambda t: -t.area()); return r
def band(r, d): return r.sized(D(d + e), 2) - r.sized(-D(d + e), 2)
def fill(box):
    big = box.enlarged(mg); act = reg(1, 0, big); a0 = (act & pya.Region(box)).area(); poly = (reg(5, 0, big) & pya.Region(box)).area()
    free = (pya.Region(box.enlarged(-sp // 2)) & pya.Region(bb.enlarged(-D(2.0)))) - act.sized(D(0.42 + e), 2) - (reg(5, 0, big) + reg(6, 0, big)).sized(D(1.1 + e), 2) \
        - reg(26, 0, big).sized(D(1.0 + e), 2) - band(reg(31, 0, big), 1.0) - band(reg(32, 0, big), 1.0) - band(reg(46, 21, big), 1.5) - reg(1, 23, big) - reg(1, 20, big)
    got = []
    for how in (pya.Polygon.TD_htrapezoids, pya.Polygon.TD_vtrapezoids, pya.Polygon.TD_htrapezoids, pya.Polygon.TD_vtrapezoids):
        good = pya.Region(); taken = {}; k = D(5)
        for b in tiles(free, how):
            x = b.enlarged(sp - 1); z = [(u, v) for u in range(x.left // k, x.right // k + 1) for v in range(x.bottom // k, x.top // k + 1)]
            if any(t.overlaps(x) for y in z for t in taken.get(y, ())): continue
            for y in z: taken.setdefault(y, []).append(b)
            good.insert(b); got.append([b.left, b.bottom, b.right, b.top])
        free = free - good.sized(sp, 2)
    return a0, poly, sum((t[2] - t[0]) * (t[3] - t[1]) for t in got), got
if mode == "calc":
    wins = [(ix, iy) for ix in range(nx) for iy in range(ny)][int(part)::int(parts)]; r = []
    for ix, iy in wins:
        b = pya.Box(bb.left + ix * w, bb.bottom + iy * w, min(bb.left + (ix + 1) * w, bb.right), min(bb.bottom + (iy + 1) * w, bb.top)); r.append([ix, iy, b.area()] + list(fill(b)))
    json.dump(r, open("%s/part%s.json" % (dir, part), "w")); print("part %s: %d windows" % (part, len(r)))
else:
    r = sum((json.load(open("%s/part%d.json" % (dir, k))) for k in range(int(parts))), []); assert len(r) == nx * ny, "windows missing"
    s = sum(x[3] for x in r); print("active %.2f %%, room for %.2f %% more, poly %.2f %%" % (P(s), P(sum(x[5] for x in r)), P(sum(x[4] for x in r))))
    old = [x.name for x in l.each_cell() if x.name.startswith("FILL_1_") or x.name.startswith("FILL_5_")]
    for x in old: l.cell(x).delete()
    print("removed %d cells of the macro's active and poly fill; left on 1/22 and 5/22: %d" % (len(old), sum(pya.Region(c.begin_shapes_rec(l.layer(a, 22))).count() for a in (1, 5))))
    f = l.create_cell("ACTFILL"); n = 0; k = 0
    for x in sorted(r, key=lambda x: x[3] / x[2]):          # emptiest windows first, so that the density gets more even; stop at the target
        if P(s) >= float(G.get("target", 36.0)): break
        for t in x[6]: f.shapes(l.layer(1, 22)).insert(pya.Box(*t))
        s += x[5]; n += 1; k += len(x[6])
    c.insert(pya.CellInstArray(f.cell_index(), pya.Trans())); print("%d rectangles in %d of %d windows: active density %.2f %%" % (k, n, len(r), P(s))); l.write(o)
