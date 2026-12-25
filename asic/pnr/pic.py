# klayout -z -r pic.py -rd def=.. -rd out=.. : draw a DEF (macros, power, wires) to PNG
import pya
ly = pya.Layout(); opt = pya.LoadLayoutOptions(); c = opt.lefdef_config
R = "/foss/pdks/ihp-sg13g2/libs.ref/"
c.lef_files = [R+"ez130_8t/lef/ez130_sg13g2_tech.lef", R+"ez130_8t/lef/ez130_8t.lef", R+"sg13g2_sram/lef/RM_IHPSG13_1P_1024x32_c2_bm_bist.lef", R+"sg13g2_sram/lef/RM_IHPSG13_1P_256x16_c2_bm_bist.lef"]
c.read_lef_with_def = False; opt.lefdef_config = c
v = pya.LayoutView(); v.load_layout(globals()["def"], opt, True); v.max_hier(); v.zoom_fit()
v.set_config("background-color", "#ffffff"); v.set_config("grid-visible", "false"); v.set_config("text-visible", "false")
v.save_image(out, 1400, 1400)
