# superseded by 30_groute, 32_droute, 34_antenna, 36_finish (kept for the mini test chip)
# global route, antenna, detailed route, fill
source pnr/common.tcl
read_corners ; read_db $run/cts.odb ; dont_use ; constrain ; rc ; set_propagated_clock [all_clocks]
set_routing_layers -signal Metal2-Metal5 -clock Metal3-Metal5
foreach {l a} {Metal2 0.25 Metal3 0.20 Metal4 0.20 Metal5 0.20} { set_global_routing_layer_adjustment $l $a }
pin_access
global_route -guide_file $run/route.guide -congestion_iterations 15 -allow_congestion -congestion_report_file $run/congestion.rpt -verbose
estimate_parasitics -global_routing
report groute
repair_design -slew_margin 10 -cap_margin 10
catch { repair_timing -setup -setup_margin 0.0 -repair_tns 50 } m ; puts "repair setup: $m"
catch { repair_timing -hold -hold_margin 0.05 -allow_setup_violations } m ; puts "repair hold: $m"
detailed_placement ; check_placement -verbose
global_route -guide_file $run/route.guide -congestion_iterations 25 -allow_congestion -congestion_report_file $run/congestion2.rpt -verbose
repair_antennas ANTENNA2 -iterations 8 -ratio_margin 15 -allow_congestion
check_placement -verbose ; estimate_parasitics -global_routing ; report groute_fixed
write_db $run/grt.odb
detailed_route -output_drc $run/drt.drc -output_maze $run/maze.log -verbose 1 -drc_report_iter_step 5 -droute_end_iter 50
write_db $run/drt0.odb
for {set i 0} {$i < 6} {incr i} {
  set n [check_antennas] ; puts "PNR antenna violations before round $i: $n" ; if {$n == 0} { break }
  repair_antennas ANTENNA2 -ratio_margin 15
  detailed_route -output_drc $run/drt.drc -verbose 1 -droute_end_iter 40
}
puts "PNR antenna violations: [check_antennas -report_file $run/antenna.rpt]"
filler_placement {DECAP32 DECAP16 DECAP8 DECAP4 FILLER16 FILLER8 FILLER4 FILLER2 FILLER1}
global_connect ; check_placement -verbose
write_db $run/route.odb ; write_def $run/$TOP.def ; write_verilog -include_pwr_gnd $run/${TOP}_pwr.v ; write_verilog $run/$TOP.v
set f [open $run/drt.drc]; puts "PNR routing DRC violations: [regexp -all {violation type} [read $f]]"; close $f
exit
