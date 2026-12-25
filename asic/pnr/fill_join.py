# puts the pieces of 57_fill.sh together. mode=join: chip.gds + the top metal fill of an older layout with the same top metals (old=) + the metal fill files -> o=
# mode=check: the filled layout o= without its fill layers must be the same as chip.gds
# klayout -b -r pnr/fill_join.py -rd mode=join -rd i=chip.gds -rd top=chip -rd old=chip_fill2.gds -rd dir=out/x/fa -rd o=chip_fill.gds
import pya
M = (8, 10, 30, 50, 67); T = (126, 134); FILL = {(a, 22) for a in (1, 5) + M + T}
if mode == "join":
    l = pya.Layout(); l.read(i); c = l.cell(top); q = pya.LoadLayoutOptions(); lm = pya.LayerMap(); k = 0
    for a in T:
        for b in (0, 22, 23, 24): lm.map(pya.LayerInfo(a, b), k); k += 1
    lm.map(pya.LayerInfo(26, 0), k); lm.map(pya.LayerInfo(9, 0), k + 1); q.set_layer_map(lm, False); x = pya.Layout(); x.read(old, q); d = x.cell(top); assert x.dbu == l.dbu
    R = lambda y, z, a, b: pya.Region() if y.find_layer(a, b) is None else pya.Region(z.begin_shapes_rec(y.find_layer(a, b))).merged()
    for a, b in [(a, b) for a in T for b in (0, 23, 24)] + [(26, 0), (9, 0)]:
        n = (R(l, c, a, b) ^ R(x, d, a, b)).count(); print("layer %d/%d against the old layout: %d differences" % (a, b, n)); assert n == 0, "the old top metal fill does not fit this layout"
    for a in T: f = l.create_cell("TMFILL%d" % a); f.shapes(l.layer(a, 22)).insert(R(x, d, a, 22)); c.insert(pya.CellInstArray(f.cell_index(), pya.Trans())); print("layer %d: %d fill shapes taken over" % (a, f.shapes(l.layer(a, 22)).size()))
    for a in M:
        t = pya.Layout(); t.read("%s/m%d.gds" % (dir, a)); f = l.create_cell("MFILL%d" % a); f.shapes(l.layer(a, 22)).insert(t.top_cell().shapes(t.layer(a, 22))); c.insert(pya.CellInstArray(f.cell_index(), pya.Trans()))
    l.write(o)
else:
    L = []
    for g in (i, o):
        x = pya.Layout(); x.read(g); n = 0
        for a, b in FILL:
            k = x.find_layer(a, b)
            if k is not None: n += sum(y.shapes(k).size() for y in x.each_cell()); x.delete_layer(k)
        for y in [y.name for y in x.each_cell() if y.name == "ACTFILL" or y.name.startswith(("MFILL", "TMFILL"))]: assert x.cell(y).is_empty(); x.cell(y).delete()
        print("%s: %d fill shapes" % (g, n)); L.append(x)
    print("without the fill layers the two layouts are %s" % ("IDENTICAL: ok" if pya.LayoutDiff().compare(L[0], L[1], pya.LayoutDiff.Silent, 0) else "DIFFERENT: NOT OK"))
