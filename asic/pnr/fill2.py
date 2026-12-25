# Metal1-Metal5 fill, window by window (the PDK macro fills the whole chip at once and needs more memory than this machine has).
# klayout -b -r pnr/fill2.py -rd i=in.gds -rd o=out.gds -rd top=chip [-rd target=0.42] [-rd win=200]
# rules: filler width 1.0-5.0, filler-filler 0.6 (the deck table says 0.6, the PDK macro 0.42: take the larger), filler-metal 0.42, filler-TRANS 1.0;
# keep out of nofill, slit and NoMetFiller. Every window is filled up to the target density (rule: 35 % on the whole chip, 25-75 % in any 800 um window).
# Windows full of wires cannot reach it: if the layer as a whole stays below 37 %, go round again with a higher target for the others
import pya
# layer=8 bbox=file.json: only this metal, reads only what it needs and writes only the fill shapes (57_fill.sh runs the five metals at the same time)
G = globals(); target = float(G.get("target", 0.42)); W = float(G.get("win", 200)); l = pya.Layout(); one = int(G.get("layer", 0))
if one:
    import json
    q = pya.LoadLayoutOptions(); lm = pya.LayerMap()
    for k, (u, v) in enumerate([(one, 0), (one, 22), (one, 23), (one, 24), (160, 0), (26, 0)]): lm.map(pya.LayerInfo(u, v), k)
    q.set_layer_map(lm, False); l.read(i, q)
else: l.read(i)
c = l.cell(top); D = lambda x: int(round(x / l.dbu))
bb = pya.Box(*json.load(open(bbox))) if one else c.bbox(); lim = bb.enlarged(-D(2.0)); w = D(W); nx = -(-bb.width() // w); ny = -(-bb.height() // w); sp = D(0.6); mg = D(5)
def reg(a, b, box): return pya.Region(c.begin_shapes_rec_touching(l.layer(a, b), box))
MIN, MAX = D(1.0), D(5.0)
def split(n):
    """cut a length into equal tiles of at most MAX with the filler spacing between them"""
    k = max(1, -(-(n + sp) // (MAX + sp))); t = (n - (k - 1) * sp) // k; return k, t
def tiles(free, mode):
    # every free rectangle that can hold the smallest tile is filled completely, up to the spacing between tiles
    op = free.sized(-(MIN // 2) + 1, 2).sized(MIN // 2 - 1, 2) & free; r = []
    for p in op.decompose_trapezoids_to_region(mode).each():
        if not p.is_box(): continue
        b = p.bbox(); g = D(0.005); w0, h0 = b.width(), b.height()
        if w0 < MIN or h0 < MIN: continue
        kx, tw = split(w0); ky, th = split(h0); tw -= tw % g; th -= th % g
        if tw < MIN or th < MIN: continue
        x0, y0 = b.left + (-b.left) % g, b.bottom + (-b.bottom) % g
        for i in range(kx):
            for j in range(ky):
                q = pya.Box(x0 + i * (tw + sp), y0 + j * (th + sp), x0 + i * (tw + sp) + tw, y0 + j * (th + sp) + th)
                if q.right <= b.right and q.top <= b.top: r.append(q)
    r.sort(key=lambda q: -q.area()); return r
for name, gl in (("Metal1", 8), ("Metal2", 10), ("Metal3", 30), ("Metal4", 50), ("Metal5", 67)):
    if one and gl != one: continue
    lay = l.layer(gl, 22); A = bb.area(); first = None
    for tgt in (target, 0.50, 0.58):
        A0 = A1 = 0
        for ix in range(nx):
            for iy in range(ny):
                box = pya.Box(bb.left + ix * w, bb.bottom + iy * w, min(bb.left + (ix + 1) * w, bb.right), min(bb.bottom + (iy + 1) * w, bb.top)); big = box.enlarged(mg); win = pya.Region(box)
                m = reg(gl, 0, big).merged(); f0 = reg(gl, 22, big).merged(); a0 = (m & win).area() + (f0 & win).area(); need = tgt * box.area() - a0; A0 += a0; A1 += a0
                if need <= 0: continue
                # half the filler spacing at the window edge, so that neighbours keep their distance
                free = pya.Region(box.enlarged(-sp // 2) & lim) - m.sized(D(0.43), 2) - f0.sized(sp, 2) - reg(gl, 23, big) - reg(gl, 24, big) - reg(160, 0, big) - reg(26, 0, big).sized(D(1.0))
                got = pya.Region()
                for mode in (pya.Polygon.TD_htrapezoids, pya.Polygon.TD_vtrapezoids, pya.Polygon.TD_htrapezoids):
                    if need <= 0: break
                    # tiles of neighbouring rectangles can touch: keep only a set with full spacing, large ones first
                    good = pya.Region(); taken = {}; k = D(5)
                    for b in tiles(free, mode):
                        if need <= 0: break
                        e = b.enlarged(sp - 1); cells = [(u, v) for u in range(e.left // k, e.right // k + 1) for v in range(e.bottom // k, e.top // k + 1)]
                        if any(q.overlaps(e) for z in cells for q in taken.get(z, ())): continue
                        for z in cells: taken.setdefault(z, []).append(b)
                        good.insert(b); need -= b.area()
                    got += good; free = free - good.sized(sp, 2)
                A1 += got.area(); c.shapes(lay).insert(got)
        if first is None: first = A0
        if A1 / A >= 0.37: break
    print("%s density %.2f %% -> %.2f %% (window target %.2f)" % (name, 100 * first / A, 100 * A1 / A, tgt), flush=True)
if one:
    t = pya.Layout(); t.dbu = l.dbu; k = t.create_cell("MFILL%d" % one); k.shapes(t.layer(one, 22)).insert(c.shapes(l.layer(one, 22))); t.write(o)
else: l.write(o)
