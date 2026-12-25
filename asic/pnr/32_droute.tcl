# detailed route (the long step). Its own process: a second detailed_route in the same one ran out of memory
# Stops after round ITER (counted from 0) and saves: rounds 0-16 take the violations from 127000 to about 300 in under 2 hours, the ones after
# that raise the costs and spend up to 35 minutes each on a few stuck nets. Those are cheaper to rip up on their own (33_local, drfix.sh)
source pnr/common.tcl
read_corners ; read_db $run/grt.odb ; dont_use ; constrain ; rc ; set_propagated_clock [all_clocks]
set_routing_layers -signal Metal2-Metal5 -clock Metal3-Metal5
detailed_route -output_drc $run/drt.drc -output_maze $run/maze.log -verbose 1 -drc_report_iter_step 5 -droute_end_iter [expr {[info exists ::env(ITER)] ? $::env(ITER) : 16}]
write_db $run/drt0.odb
puts "PNR violations left after detailed route: [regexp -all -line {^violation type} [read [open $run/drt.drc]]]"
exit
