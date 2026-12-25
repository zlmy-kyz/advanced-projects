# run the PDK fill macros window by window. mode=cut: cut the chip into n x n windows with some margin, each with its own seal-ring frame (the macros fill inside it);
# mode=join: copy the new fill shapes of all windows back into the full chip
# klayout -b -r pnr/fillwin.py -rd mode=cut|join -rd i=chip.gds -rd top=chip -rd dir=out/x/fw -rd n=3 [-rd o=out.gds]
import pya, os
n = int(n); l = pya.Layout(); l.read(i); c = l.cell(top); u = 1 / l.dbu; D = lambda x: int(round(x * u)); bb = c.bbox()
FILL = ((1, 22), (5, 22), (126, 22), (134, 22))
xs = [bb.left + bb.width() * k // n for k in range(n + 1)]; ys = [bb.bottom + bb.height() * k // n for k in range(n + 1)]
wins = [(ix, iy, pya.Box(xs[ix], ys[iy], xs[ix + 1], ys[iy + 1])) for ix in range(n) for iy in range(n)]
if mode == "cut":
    for ix, iy, w in wins:
        t = pya.Layout(); t.dbu = l.dbu
        for li in l.layer_indexes(): t.insert_layer_at(li, l.get_info(li))
        k = t.cell(l.clip_into(c.cell_index(), t, w.enlarged(D(12)))); k.name = "win"
        k.shapes(t.layer(39, 0)).insert((pya.Region(w.enlarged(D(3))) - pya.Region(w.enlarged(-D(1.5)))).merged()[0])     # 3 um between the fill of two windows
        t.write("%s/w%d%d.gds" % (dir, ix, iy))
else:
    A = bb.area()
    for ix, iy, w in wins:
        t = pya.Layout(); t.read("%s/f%d%d.gds" % (dir, ix, iy)); k = t.cell("win")
        for a, b in FILL:
            old = pya.Region(c.begin_shapes_rec_touching(l.layer(a, b), w.enlarged(D(12)))); new = pya.Region(k.begin_shapes_rec(t.layer(a, b)))
            q = l.create_cell("FILL_%d_%d%d" % (a, ix, iy)); q.shapes(l.layer(a, b)).insert((new.merged() - old) & pya.Region(w)); c.insert(pya.CellInstArray(q.cell_index(), pya.Trans()))
        del t
    for a, b in ((1, 0), (5, 0), (126, 0), (134, 0)):
        s = 0
        for ix, iy, w in wins:
            r = pya.Region(c.begin_shapes_rec_touching(l.layer(a, b), w)) + pya.Region(c.begin_shapes_rec_touching(l.layer(a, 22), w)); s += (r & pya.Region(w)).area()
        print("layer %d density %.2f %%" % (a, 100.0 * s / A))
    l.write(o)
