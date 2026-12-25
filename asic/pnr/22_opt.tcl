# step 3: fix slew, setup and hold with the real clock tree
source pnr/common.tcl
read_corners ; read_db $run/cts2.odb ; dont_use ; constrain ; rc ; set_propagated_clock [all_clocks]
set_dont_touch [get_cells {u_cd.* u_cm.* u_ci u_cr* u_dly* u_ckm* u_ckg*}] ; estimate_parasitics -placement
source pnr/latency.tcl ; latency
estimate_parasitics -placement
repair_design -slew_margin 15 -cap_margin 15
detailed_placement ; estimate_parasitics -placement ; report slew_fixed
catch { repair_timing -setup -setup_margin 0.05 -repair_tns 100 -effort high } m ; puts "repair setup: $m"
detailed_placement ; estimate_parasitics -placement ; report setup_fixed
catch { repair_timing -hold -hold_margin 0.05 -allow_setup_violations } m ; puts "repair hold: $m"
detailed_placement ; check_placement -verbose ; estimate_parasitics -placement
latency ; report hold_fixed ; groups 24 ; groups 10 min fast
report_clock_skew
report_check_types -scenes slow -max_slew -violators
write_db $run/cts.odb
exit
