# post-route edits (pnr/eco.tcl, list in $run/$ECO), then route the touched nets. db $FROM -> db $TO; DRY=1 stops after the placement check
source pnr/common.tcl
read_corners ; read_db $run/$::env(FROM) ; dont_use ; constrain ; rc ; set_propagated_clock [all_clocks]
set_routing_layers -signal Metal2-Metal5 -clock Metal3-Metal5
set block [ord::get_db_block]; set tech [ord::get_db_tech]
source pnr/eco.tcl
check_placement -verbose ; puts "PNR eco: placement legal"
if {[info exists ::env(DRY)]} { exit }
detailed_route -output_drc $run/$::env(TO).drc -verbose 1 -droute_end_iter [expr {[info exists ::env(ITER)] ? $::env(ITER) : 3}]
write_db $run/$::env(TO)
puts "PNR eco: violations left [regexp -all -line {^violation type} [read [open $run/$::env(TO).drc]]]"
exit
