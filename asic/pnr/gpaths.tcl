# worst paths on the globally routed db (parasitics from the global route). env PAT: endpoint pin patterns
source pnr/common.tcl
read_corners ; read_db $run/$::env(ODB) ; dont_use ; constrain ; rc ; set_propagated_clock [all_clocks]
set_routing_layers -signal Metal2-Metal5 -clock Metal3-Metal5
foreach {l a} {Metal2 0.25 Metal3 0.20 Metal4 0.20 Metal5 0.20} { set_global_routing_layer_adjustment $l $a }
global_route -congestion_iterations 25 -allow_congestion ; estimate_parasitics -global_routing ; report again
foreach p $::env(PAT) { puts "######## $p" ; report_checks -path_delay max -scenes slow -to [get_pins $p] -fields {cap slew fanout} -digits 3 -format full }
puts "######## slews" ; report_check_types -scenes slow -max_slew -max_capacitance -violators
exit
