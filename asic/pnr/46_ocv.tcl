# on-chip variation: the signoff data with early/late derates. How far do hold and Fmax move, which endpoints need a delay cell, how much setup slack do they have. T = signoff period, D = derates to try
source pnr/common.tcl
foreach c $corners { set L($c) [list $R/ez130_8t/lib/ez130_8t_$EZ($c).lib.gz]; foreach m $SRAMS { lappend L($c) $R/sg13g2_sram/lib/${m}_$SR($c).lib.gz }; foreach f $L($c) { read_liberty $f } }
read_db $run/[expr {[info exists ::env(ODB)] ? $::env(ODB) : "route.odb"}]
read_spef -name nom $run/[expr {[info exists ::env(SPEF)] ? $::env(SPEF) : "$TOP.spef"}]
foreach c $corners { define_scene $c -liberty $L($c) -spef nom }
constrain ; set_propagated_clock [all_clocks]
catch { puts "PNR ocv: crpr enabled $::sta_crpr_enabled mode $::sta_crpr_mode" }
proc nbad {c} { set n 0; set tns 0; foreach p [find_timing_paths -path_delay min -scenes $c -group_path_count 60000 -endpoint_path_count 1 -slack_max 0] { incr n; set tns [expr {$tns+[get_property $p slack]}] }; return [format "%d (%.1f)" $n $tns] }
foreach d [expr {[info exists ::env(D)] ? $::env(D) : "0 0.03 0.05"}] {
  set_timing_derate -early [expr {1-$d}]; set_timing_derate -late [expr {1+$d}]
  set s [ws max slow]
  puts [format "PNR ocv %.0f%%: Fmax slow %.1f MHz; hold ws slow %.3f typ %.3f fast %.3f; failing endpoints (tns) slow %s typ %s fast %s" [expr {100*$d}] [expr {1000.0/($T-$s)}] [ws min slow] [ws min typ] [ws min fast] [nbad slow] [nbad typ] [nbad fast]]
}
report_checks -path_delay min -scenes slow -format full_clock_expanded -digits 3
report_checks -path_delay min -scenes fast -format full_clock_expanded -digits 3
# hold list at the last derate: endpoint, worst hold slack per corner, setup slack (slow, same derate)
if {[info exists ::env(LIST)]} {
  array set H {}
  foreach c $corners { foreach p [find_timing_paths -path_delay min -scenes $c -group_path_count 60000 -endpoint_path_count 1 -slack_max 0.02] { set H([get_full_name [get_property $p endpoint]],$c) [get_property $p slack]; set E([get_full_name [get_property $p endpoint]]) 1 } }
  foreach p [find_timing_paths -path_delay max -scenes slow -group_path_count 60000 -endpoint_path_count 1] { set S([get_full_name [get_property $p endpoint]]) [get_property $p slack] }
  set f [open $run/$::env(LIST) w]
  foreach e [lsort [array names E]] { set l $e; foreach c $corners { append l " " [expr {[info exists H($e,$c)] ? [format %.3f $H($e,$c)] : "-"}] }; puts $f "$l [expr {[info exists S($e)] ? [format %.3f $S($e)] : {-}}]" }
  close $f; puts "PNR ocv: [array size E] endpoints in $::env(LIST)"
}
exit
