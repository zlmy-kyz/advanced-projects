# shared setup for all P&R steps. env: RUN (output dir), T (period ns), SKEW (planned SRAM clock lead, used before CTS)
set TOP [expr {[info exists ::env(TOP)] ? $::env(TOP) : "chip"}]; set run $::env(RUN); set T $::env(T); set SKEW $::env(SKEW)
set P /foss/pdks/ihp-sg13g2; set R $P/libs.ref
set SRAMS {RM_IHPSG13_1P_1024x32_c2_bm_bist RM_IHPSG13_1P_256x16_c2_bm_bist}
set corners {slow typ fast}
array set EZ {slow ss_1p08v_125c typ tt_1p20v_25c fast ff_1p32v_m40c}
array set SR {slow slow_1p08V_125C typ typ_1p20V_25C fast fast_1p32V_m55C}
proc read_lefs {} { global R SRAMS; read_lef $R/ez130_8t/lef/ez130_sg13g2_tech.lef; read_lef $R/ez130_8t/lef/ez130_8t.lef; foreach m $SRAMS { read_lef $R/sg13g2_sram/lef/$m.lef } }
proc read_corners {} {
  global R SRAMS corners EZ SR
  foreach c $corners {
    set l [list $R/ez130_8t/lib/ez130_8t_$EZ($c).lib.gz]
    foreach m $SRAMS { lappend l $R/sg13g2_sram/lib/${m}_$SR($c).lib.gz }
    foreach f $l { read_liberty $f }
    define_scene $c -liberty $l
  }
}
proc dont_use {} { set f [open syn/ez_exclude.cells]; foreach l [split [read $f] "\n"] { set l [string trim $l]; if {$l ne "" && ![string match "#*" $l]} { catch { set_dont_use $l } } }; close $f }
proc macro_ck {} { return [get_pins -of_objects [get_cells -hierarchical -filter "ref_name=~RM_IHPSG13*" *] -filter "name==A_CLK"] }
proc constrain {} {
  global T
  create_clock -name clk -period $T [get_ports clk]
  set_clock_uncertainty -setup 0.20 [get_clocks clk]; set_clock_uncertainty -hold 0.05 [get_clocks clk]
  set in [all_inputs -no_clocks]; set o [all_outputs]
  set_input_delay  -max [expr $T*0.3] -clock clk $in; set_input_delay -min 1.5 -clock clk $in
  # LEDs and UART TX go to asynchronous slow devices (false paths in the FPGA version): here they only have to leave the chip within one cycle
  set_output_delay -max 0 -clock clk $o;  set_output_delay -min 0 -clock clk $o
  set_driving_cell -lib_cell BUFX4 [all_inputs]; set_input_transition 0.15 [get_ports clk]; set_load 0.02 $o
  # own slew limits, tighter than the libraries: data 1.0 ns (cells allow 5.33), clock 0.60 ns; SRAM pins keep their library limit of 0.595 ns
  # (0.60 for every net costs 17 % of the logic area in buffers and blocks the routing channels)
  set_max_transition [expr {[info exists ::env(MT)] ? $::env(MT) : 1.0}] [current_design] ; set_max_transition 0.60 -clock_path [get_clocks clk]
}
proc plan_skew {} { global SKEW; set_clock_latency $SKEW [get_clocks clk]; set k [macro_ck]; puts "PNR SRAM clock pins: [llength $k]"; set_clock_latency 0 $k }
# wire RC fitted to the extracted full chip (pnr/rcfit.py). No -corner on set_layer_rc: with it the db values that set_wire_rc reads stay at the LEF defaults
# -signal / -clock numbers include the vias of a typical net; ESTC scales the capacitance for detours that the placement estimate does not see
proc rc {} {
  set k [expr {[info exists ::env(ESTC)] ? $::env(ESTC) : 1.0}]
  foreach {l re ca} {Metal1 0.000844 0.000190 Metal2 0.000515 0.000189 Metal3 0.000515 0.000188 Metal4 0.000515 0.000190 Metal5 0.000515 0.000165} { set_layer_rc -layer $l -resistance $re -capacitance $ca }
  foreach v {Via1 Via2 Via3 Via4} { set_layer_rc -via $v -resistance 0.020 }
  set_wire_rc -signal -resistance 0.00150 -capacitance [expr {0.000189*$k}] ; set_wire_rc -clock -resistance 0.00095 -capacitance [expr {0.000180*$k}]
}
proc area {m} { set a 0; foreach i [[ord::get_db_block] getInsts] { set c [$i getMaster]; if {[$c isBlock]==$m} { set a [expr $a + [$c getWidth]/1000.0*[$c getHeight]/1000.0] } }; return $a }
proc ws {d c} { set p [lindex [find_timing_paths -path_delay $d -scenes $c -group_path_count 1] 0]; if {$p eq "" || $p eq "NULL"} { return 999 }; return [get_property $p slack] }
proc report {tag} {
  global T; set s "PNR $tag"
  foreach c {slow typ fast} { append s [format "  %s setup %.3f hold %.3f" $c [ws max $c] [ws min $c]] }
  puts $s; puts [format "PNR %s Fmax(slow) %.1f MHz  std %.0f um2" $tag [expr 1000.0/($T-[ws max slow])] [area 0]]
  puts "PNR $tag slew/cap/fanout violations: [sta::max_slew_violation_count] / [sta::max_capacitance_violation_count] / [sta::max_fanout_violation_count]"
}
proc groups {n {dir max} {c slow}} {
  global T; array set g {}
  foreach p [find_timing_paths -path_delay $dir -scenes $c -group_path_count 20000 -endpoint_path_count 1] {
    set s [get_property $p slack]; set e [get_full_name [get_property $p endpoint]]; set b [get_full_name [get_property $p startpoint]]
    set k [regsub -all {\[[0-9]+\]} [regsub {(_reg)?/.*} $e {}] {}]; if {[regexp {^_[0-9]+_$} $k]} { set k "_misc_" }
    if {![info exists g($k)]} { set g($k) [list $s 1 $b $e] } else { set v $g($k); set g($k) [list [lindex $v 0] [expr [lindex $v 1]+1] [lindex $v 2] [lindex $v 3]] }
  }
  set r {}; foreach k [array names g] { lappend r [concat $k $g($k)] }
  foreach x [lrange [lsort -real -index 1 $r] 0 $n] { puts [format "END %s %7.3f  x%-4d %-34s <- %-44s %s" $dir [lindex $x 1] [lindex $x 2] [lindex $x 0] [lindex $x 3] [lindex $x 4]] }
}
