# proves that two layouts are the same except for the active and poly fill: the fill cells must have shapes on 1/22 or 5/22 only, and without them both layouts must be identical
# klayout -b -r pnr/fill_diff.py -rd a=before.gds -rd b=after.gds
import pya
L = []; ok = True
for f in (a, b):
    x = pya.Layout(); x.read(f); names = [y.name for y in x.each_cell() if y.name == "ACTFILL" or y.name.startswith("FILL_1_") or y.name.startswith("FILL_5_")]; used = set(); n = 0
    for y in names:
        z = x.cell(y); assert z.child_instances() == 0; used |= {x.get_info(k).to_s() for k in x.layer_indexes() if z.shapes(k).size()}; n += sum(z.shapes(k).size() for k in x.layer_indexes()); z.delete()
    print("%s: %d fill cells, %d shapes on %s" % (f, len(names), n, sorted(used))); ok = ok and used <= {"1/22", "5/22"}
    for k in (x.find_layer(1, 22), x.find_layer(5, 22)):        # an empty layer is no difference
        if k is not None: assert pya.Region(x.top_cell().begin_shapes_rec(k)).is_empty(); x.delete_layer(k)
    L.append(x)
same = pya.LayoutDiff().compare(L[0], L[1], pya.LayoutDiff.Silent | pya.LayoutDiff.WithMetaInfo if hasattr(pya.LayoutDiff, "WithMetaInfo") else pya.LayoutDiff.Silent, 0)
print("without the fill cells the two layouts are %s" % ("IDENTICAL: ok" if same and ok else "DIFFERENT: NOT OK"))
