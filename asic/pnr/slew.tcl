source pnr/common.tcl
read_corners ; read_db $run/$::env(DB) ; constrain ; rc ; set_propagated_clock [all_clocks] ; estimate_parasitics -placement
report_check_types -scenes slow -max_slew -violators
exit
