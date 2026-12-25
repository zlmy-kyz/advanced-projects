# quick congestion look on a placed database: global route with overflow allowed, report where
source pnr/common.tcl
read_corners ; read_db $run/$::env(DB) ; constrain ; rc ; set_propagated_clock [all_clocks]
set_routing_layers -signal Metal2-Metal5 -clock Metal3-Metal5
foreach {l a} {Metal2 0.25 Metal3 0.20 Metal4 0.20 Metal5 0.20} { set_global_routing_layer_adjustment $l $a }
global_route -congestion_iterations 5 -allow_congestion -congestion_report_file $run/cong.rpt -verbose
exit
