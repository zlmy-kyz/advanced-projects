# static IR drop at the typical corner with the extracted parasitics; supply enters on the TopMetal2 straps
source pnr/common.tcl
foreach c $corners { set L($c) [list $R/ez130_8t/lib/ez130_8t_$EZ($c).lib.gz]; foreach m $SRAMS { lappend L($c) $R/sg13g2_sram/lib/${m}_$SR($c).lib.gz }; foreach f $L($c) { read_liberty $f } }
read_db $run/route.odb
read_spef -name nom $run/$TOP.spef
foreach c $corners { define_scene $c -liberty $L($c) -spef nom }
constrain ; set_propagated_clock [all_clocks]
set_power_activity -input -activity 0.1
report_power -scene typ
foreach n {VDD VSS} { check_power_grid -net $n ; analyze_power_grid -net $n -corner typ -source_type STRAPS }
exit
