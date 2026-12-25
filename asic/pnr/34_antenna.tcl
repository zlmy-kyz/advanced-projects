# one round of antenna repair after detailed routing: db $FROM -> db $TO. Repeat until the count is 0
source pnr/common.tcl
read_corners ; read_db $run/$::env(FROM) ; dont_use ; constrain ; rc ; set_propagated_clock [all_clocks]
set_routing_layers -signal Metal2-Metal5 -clock Metal3-Metal5
set n [check_antennas] ; puts "PNR antenna violations in $::env(FROM): $n"
if {$n > 0} {
  repair_antennas ANTENNA2 -ratio_margin 15
  detailed_route -output_drc $run/$::env(TO).drc -verbose 1 -droute_end_iter [expr {[info exists ::env(ITER)] ? $::env(ITER) : 3}]
  puts "PNR antenna violations after repair: [check_antennas -report_file $run/antenna.rpt]"
}
write_db $run/$::env(TO)
exit
