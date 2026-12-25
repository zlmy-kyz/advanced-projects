# global route, repair with global-route parasitics (several rounds: every repair moves some wires), antenna diodes. env GR: rounds
source pnr/common.tcl
read_corners ; read_db $run/cts.odb ; dont_use ; constrain ; rc ; set_propagated_clock [all_clocks]
set_routing_layers -signal Metal2-Metal5 -clock Metal3-Metal5
foreach {l a} {Metal2 0.25 Metal3 0.20 Metal4 0.20 Metal5 0.20} { set_global_routing_layer_adjustment $l $a }
source pnr/latency.tcl
set_dont_touch [get_cells {u_cd.* u_cm.* u_ci u_cr* u_dly* u_ckm* u_ckg*}]
pin_access
# full global route once; afterwards only the nets touched by a repair are routed again (a new full route sends other nets on detours every time, which undoes the repair)
global_route -guide_file $run/route.guide -congestion_iterations 30 -allow_congestion -congestion_report_file $run/congestion.rpt -verbose
estimate_parasitics -global_routing ; report groute0 ; latency
for {set i 1} {$i <= [expr {[info exists ::env(GR)] ? $::env(GR) : 3}]} {incr i} {
  repair_design -slew_margin 20 -cap_margin 20
  catch { repair_timing -setup -setup_margin 0.05 -repair_tns 100 } m ; puts "repair setup: $m"
  catch { repair_timing -hold -hold_margin 0.05 -allow_setup_violations } m ; puts "repair hold: $m"
  report repaired$i
  global_route -start_incremental -allow_congestion ; detailed_placement ; global_route -end_incremental -allow_congestion -congestion_report_file $run/congestion.rpt
  estimate_parasitics -global_routing ; report legal$i
}
# antennas last (the timing repair does not run after it) and with diodes only: the jumpers send nets on long detours and cost 10 MHz
repair_antennas ANTENNA2 -iterations 8 -ratio_margin 15 -allow_congestion -diode_only
check_placement -verbose ; estimate_parasitics -global_routing ; report groute_fixed ; puts "PNR antenna violations left for after detailed routing: [check_antennas]"
latency ; groups 16 ; groups 8 min fast
puts "######## slews" ; report_check_types -scenes slow -max_slew -max_capacitance -violators
write_db $run/grt.odb
# gate for the long detailed route: env GATE = lowest slow-corner slack accepted
set v [expr {[sta::max_slew_violation_count]+[sta::max_capacitance_violation_count]+[sta::max_fanout_violation_count]}] ; set w [ws max slow] ; set h [ws min fast]
if {[info exists ::env(GATE)] && ($v > 10 || $w < $::env(GATE) || $h < 0)} { puts "PNR gate: stop (violations $v, setup $w, hold $h)" ; exit 3 }
exit
