# the checks that 41_sta does not list: pulse width, period, recovery/removal, clock gating, missing constraints. Run it with T = the signoff period
source pnr/common.tcl
foreach c $corners { set L($c) [list $R/ez130_8t/lib/ez130_8t_$EZ($c).lib.gz]; foreach m $SRAMS { lappend L($c) $R/sg13g2_sram/lib/${m}_$SR($c).lib.gz }; foreach f $L($c) { read_liberty $f } }
read_db $run/route.odb
read_spef -name nom $run/$TOP.spef
foreach c $corners { define_scene $c -liberty $L($c) -spef nom }
constrain ; set_propagated_clock [all_clocks]
report "at T=$T"
puts "== check_setup"; check_setup -verbose
# expected without parasitics: the clkload cells (dummy loads of the clock tree) and unused SRAM outputs. Anything else is a real net with a missing load
puts "== parasitics"; report_parasitic_annotation -report_unannotated
foreach c $corners {
  puts "== $c violators"; report_check_types -scenes $c -violators
  puts "== $c pulse width"; report_check_types -scenes $c -min_pulse_width -min_period -digits 3
}
foreach g {recovery removal} { puts "== $g"; report_check_types -scenes slow -$g -digits 3 }
puts "== clock gating"; report_check_types -scenes slow -clock_gating_setup -digits 3; report_check_types -scenes fast -clock_gating_hold -digits 3
set g 0; set w 999
foreach p [find_timing_paths -path_delay max -scenes slow -group_path_count 60000 -endpoint_path_count 1] { if {[string match CGX* [get_property [get_cells -of_objects [get_property $p endpoint]] ref_name]]} { incr g; set s [get_property $p slack]; if {$s<$w} { set w $s } } }
puts "PNR clock gating cells: [llength [get_cells -filter "ref_name=~CGX*" *]], timed: $g, worst setup slack (slow) $w"
puts "PNR checks done"
exit
