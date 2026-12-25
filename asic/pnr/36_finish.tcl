# decap and filler cells, final database, netlists
source pnr/common.tcl
read_corners ; read_db $run/$::env(FROM)
puts "PNR antenna violations: [check_antennas -report_file $run/antenna.rpt]"
filler_placement {DECAP32 DECAP16 DECAP8 DECAP4 FILLER16 FILLER8 FILLER4 FILLER2 FILLER1}
global_connect ; check_placement -verbose
write_db $run/route.odb ; write_def $run/$TOP.def ; write_verilog -include_pwr_gnd $run/${TOP}_pwr.v ; write_verilog $run/$TOP.v
set f [open $run/drt.drc]; puts "PNR routing DRC violations: [regexp -all {violation type} [read $f]]"; close $f
exit
