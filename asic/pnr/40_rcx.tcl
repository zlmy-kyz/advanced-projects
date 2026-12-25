# parasitic extraction from the routed layout
source pnr/common.tcl
read_corners ; read_db $run/[expr {[info exists ::env(ODB)] ? $::env(ODB) : "route.odb"}] ; constrain ; set_propagated_clock [all_clocks]
define_process_corner -ext_model_index 0 X
set_extraction_rules_file $P/libs.tech/librelane/openrcx/IHP_rcx_patterns.rules
extract_parasitics -lef_res -coupling_threshold 0.1
write_spef $run/[expr {[info exists ::env(ODB)] ? "pre.spef" : "$TOP.spef"}]
exit
