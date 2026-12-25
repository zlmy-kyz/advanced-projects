# second placement round: split the clock gates by position, place again with the repaired cell sizes. env GMAX (flops per gate), GLEAD
source pnr/common.tcl
read_corners ; read_db $run/p0.odb ; source pnr/placeopt.tcl
remove_buffers
source pnr/gates.tcl ; split_gates [expr {[info exists ::env(GMAX)] ? $::env(GMAX) : 16}] 100000
dont_use ; constrain ; plan_skew ; plan_gates ; rc
set_dont_touch [get_cells {u_cd.* u_cm.*}]
eval global_placement [expr {[info exists ::env(USEGRT)] ? "-routability_use_grt" : ""}] -skip_io -skip_initial_place -density $::env(DENS) -timing_driven -routability_driven
write_db $run/p1.odb
exit
