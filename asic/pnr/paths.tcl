# print the worst slow path of given endpoint patterns. env ODB, PAT (list)
source pnr/common.tcl
read_corners ; read_db $run/$::env(ODB) ; dont_use ; constrain
if {[info exists ::env(PROP)]} { set_propagated_clock [all_clocks] } else { plan_skew }
rc ; estimate_parasitics -placement
foreach p $::env(PAT) { puts "######## $p" ; report_checks -path_delay max -scenes slow -to [get_pins $p] -fields {cap slew fanout} -digits 3 -format full }
exit
