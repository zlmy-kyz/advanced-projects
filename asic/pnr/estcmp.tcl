# how good is the placement estimate? run on a routed db and compare with 41_sta of the same db
source pnr/common.tcl
read_corners ; read_db $run/$::env(ODB) ; dont_use ; constrain ; set_propagated_clock [all_clocks]
source pnr/latency.tcl
rc ; estimate_parasitics -placement ; latency ; report est ; groups 6
exit
