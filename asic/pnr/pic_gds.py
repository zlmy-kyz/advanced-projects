# klayout -z -nc -rx -r pnr/pic_gds.py -rd i=chip.gds -rd o=dir -rd boxes=name:x:y:w,... : pictures of the real layout in the PDK's layer colours (QT_QPA_PLATFORM=offscreen)
# marker layers without any mask meaning (SRAM body, prBoundary, nofill, pins ...) are hidden, otherwise they cover the macros
import pya
v = pya.LayoutView(); v.load_layout(i, True); v.load_layer_props("/foss/pdks/ihp-sg13g2/libs.tech/klayout/tech/sg13g2.lyp"); v.max_hier()
for k, x in (("background-color", "#000000"), ("grid-visible", "false"), ("text-visible", "false"), ("cell-box-visible", "false")): v.set_config(k, x)
DRAWN = {1, 5, 6, 8, 10, 19, 29, 30, 49, 50, 66, 67, 125, 126, 133, 134}; shown = []
it = v.begin_layers()
while not it.at_end():
    p = it.current(); a, b = p.source_layer, p.source_datatype
    if not p.has_children(): 
        q = p.dup(); q.visible = a in DRAWN and b == 0; v.set_layer_properties(it, q)
        if q.visible: shown.append(p.name)
    it.next()
print("shown:", shown)
for n, x, y, w in [q.split(":") for q in boxes.split(",")]:
    x, y, w = float(x), float(y), float(w); v.zoom_box(pya.DBox(x, y, x + w, y + w)); v.save_image("%s/%s.png" % (o, n), 2400, 2400)
