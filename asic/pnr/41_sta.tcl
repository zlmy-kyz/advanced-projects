# signoff STA: post-route netlist + extracted parasitics, slow / typical / fast, real clock tree
source pnr/common.tcl
foreach c $corners { set L($c) [list $R/ez130_8t/lib/ez130_8t_$EZ($c).lib.gz]; foreach m $SRAMS { lappend L($c) $R/sg13g2_sram/lib/${m}_$SR($c).lib.gz }; foreach f $L($c) { read_liberty $f } }
read_db $run/[expr {[info exists ::env(ODB)] ? $::env(ODB) : "route.odb"}]
read_spef -name nom $run/[expr {[info exists ::env(ODB)] ? "pre.spef" : "$TOP.spef"}]
foreach c $corners { define_scene $c -liberty $L($c) -spef nom }
constrain ; set_propagated_clock [all_clocks]
report_parasitic_annotation
source pnr/latency.tcl ; latency ; report signoff
foreach c $corners { puts "== $c" ; report_check_types -scenes $c -max_slew -max_capacitance -violators }
groups 20 ; groups 12 min fast ; groups 8 min slow
report_clock_skew
report_power -scene typ
report_checks -path_delay max -scenes slow -fields {slew cap fanout} -digits 3
report_checks -path_delay min -scenes fast -fields {slew cap fanout} -digits 3
exit
