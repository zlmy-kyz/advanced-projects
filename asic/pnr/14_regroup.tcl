# the flops have moved: strip the old buffers, group the flops of every clock gate again by their final position, then buffer and fix timing. env GMAX, SPAN
source pnr/common.tcl
read_corners ; read_db $run/p1.odb ; source pnr/placeopt.tcl
set_dont_touch [get_cells {u_cd.* u_cm.*}]
remove_buffers
source pnr/gates.tcl ; split_gates [expr {[info exists ::env(GMAX)] ? $::env(GMAX) : 16}] [expr {[info exists ::env(SPAN)] ? $::env(SPAN) : 260}]
dont_use ; constrain ; plan_skew ; plan_gates ; rc
estimate_parasitics -placement ; repair_design -slew_margin 10 -cap_margin 10
if {![info exists ::env(TIE)] || !$::env(TIE)} { repair_tie_fanout TIEHI/Y ; repair_tie_fanout TIELO/Y }
legal ; report regrouped ; fixt 100 ; fixt 100 ; check_placement -verbose
report placed ; groups 24
write_db $run/place.odb
exit
