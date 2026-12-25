# timing estimate: netlist -> floorplan with real SRAM macros -> placement -> buffering and repair -> slow-corner STA
# no clock tree, no routing. env: OUT T SKEW DIE (um, square) DENS
source syn/setup.tcl
set DIE [expr {[info exists ::env(DIE)] ? $::env(DIE) : 2400}]; set DENS [expr {[info exists ::env(DENS)] ? $::env(DENS) : 0.65}]
read_lef $P/ez130_8t/lef/ez130_sg13g2_tech.lef ; read_lef $P/ez130_8t/lef/ez130_8t.lef
read_lef $P/sg13g2_sram/lef/RM_IHPSG13_1P_512x32_c2_bm_bist.lef ; read_lef $P/sg13g2_sram/lef/RM_IHPSG13_1P_1024x32_c2_bm_bist.lef ; read_lef $P/sg13g2_sram/lef/RM_IHPSG13_1P_256x16_c2_bm_bist.lef
read_libs
read_verilog $out/net.v ; link_design chip
set f [open syn/ez_exclude.cells]; foreach l [split [read $f] "\n"] { set l [string trim $l]; if {$l ne "" && ![string match "#*" $l]} { catch { set_dont_use $l } } }; close $f
constrain ; rc
puts [format "QUICK start cells %d  std %.0f  macro %.0f um2  zero-wire wns %.3f" [llength [[ord::get_db_block] getInsts]] [area 0] [area 1] [wns]]
initialize_floorplan -die_area "0 0 $DIE $DIE" -core_area "20 20 [expr $DIE-20] [expr $DIE-20]" -site CoreSite ; make_tracks
place_pins -hor_layers Metal3 -ver_layers Metal2
if {[file exists $out/macros.tcl]} { source $out/macros.tcl } else {
  global_placement -skip_io -density $DENS
  rtl_macro_placer -min_channel_size {10 10} -target_util $DENS
  write_macro_placement $out/macros.tcl }
cut_rows -halo_width_x 4 -halo_width_y 4
global_placement -skip_io -density $DENS
estimate_parasitics -placement
buffer_ports -inputs -outputs -buffer_cell BUFX2
repair_design -slew_margin 10 -cap_margin 10
global_placement -skip_io -density $DENS -timing_driven
estimate_parasitics -placement ; repair_design -slew_margin 10 -cap_margin 10
detailed_placement ; estimate_parasitics -placement
puts [format "QUICK before repair wns %.3f" [wns]]
catch { repair_timing -setup -setup_margin 0 -repair_tns 30 } ; catch { detailed_placement } ; estimate_parasitics -placement
puts [format "QUICK final T %.2f skew %.2f wns %.3f -> Tmin %.2f ns  Fmax %.1f MHz   std %.0f um2" $T $SKEW [wns] [expr $T-[wns]] [expr 1000.0/($T-[wns])] [area 0]]
groups 34
report_checks -path_delay max -group_path_count 3 -fields {fanout} -digits 3
write_db $out/quick.odb
exit
