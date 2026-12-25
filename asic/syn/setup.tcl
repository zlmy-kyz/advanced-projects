# common setup: technology, libraries, constraints. env: OUT, T (period ns), SKEW (how much earlier the SRAM clock is, ns)
set out $::env(OUT); set T $::env(T); set SKEW [expr {[info exists ::env(SKEW)] ? $::env(SKEW) : 0}]
set P /foss/pdks/ihp-sg13g2/libs.ref
proc read_libs {} {
  read_liberty out/lib/ez130_8t_ss_1p08v_125c.lib
  read_liberty out/lib/RM_IHPSG13_1P_512x32_c2_bm_bist_slow_1p08V_125C.lib
  read_liberty out/lib/RM_IHPSG13_1P_1024x32_c2_bm_bist_slow_1p08V_125C.lib
  read_liberty out/lib/RM_IHPSG13_1P_256x16_c2_bm_bist_slow_1p08V_125C.lib
}
proc constrain {} {
  global T SKEW
  create_clock -name clk -period $T [get_ports clk]
  set_clock_uncertainty 0.25 [get_clocks clk]
  # core flops see the clock SKEW later than the SRAMs
  if {$SKEW != 0} {
    set_clock_latency $SKEW [get_clocks clk]
    foreach i [get_cells -hierarchical *] { }
    set_clock_latency 0 [get_pins -of_objects [get_cells -filter "ref_name=~RM_IHPSG13*" *] -filter "name==A_CLK"]
  }
  set_input_delay [expr $T*0.3] -clock clk [get_ports {rst uart_rxd btn* sw*}]
  set_output_delay [expr $T*0.3] -clock clk [get_ports {uart_txd led*}]
  set_driving_cell -lib_cell BUFX4 [all_inputs] ; set_load 0.006 [all_outputs]
}
proc rc {} {
  foreach {l re ca} {Metal2 0.00253519 0.000169121 Metal3 0.00154329 0.000182832 Metal4 0.000631424 0.000166454 Metal5 0.000684051 0.0000857431} { set_layer_rc -layer $l -resistance $re -capacitance $ca }
  set_wire_rc -signal -layers {Metal2 Metal3 Metal4 Metal5}
}
proc area {{m 0}} { set a 0; foreach i [[ord::get_db_block] getInsts] { set c [$i getMaster]; if {[$c isBlock]==$m} { set a [expr $a + [$c getWidth]/1000.0*[$c getHeight]/1000.0] } }; return $a }
proc wns {} { return [expr 1e9*[sta::worst_slack_cmd max]] }
# worst path per endpoint group
proc groups {n} {
  global T; array set g {}
  foreach p [find_timing_paths -path_delay max -group_path_count 20000 -endpoint_path_count 1] {
    set s [get_property $p slack]; set e [get_full_name [get_property $p endpoint]]; set b [get_full_name [get_property $p startpoint]]
    set k [regsub -all {\[[0-9]+\]} [regsub {(_reg)?/.*} $e {}] {}]
    if {[regexp {^_[0-9]+_$} $k]} { set k "_misc_" }
    if {![info exists g($k)]} { set g($k) [list $s 1 $b $e] } else { set v $g($k); set g($k) [list [lindex $v 0] [expr [lindex $v 1]+1] [lindex $v 2] [lindex $v 3]] }
  }
  set r {}; foreach k [array names g] { lappend r [concat $k $g($k)] }
  foreach x [lrange [lsort -real -index 1 $r] 0 $n] { puts [format "END %6.2f ns  x%-4d %-36s <- %-46s %s" [expr $T-[lindex $x 1]] [lindex $x 2] [lindex $x 0] [lindex $x 3] [lindex $x 4]] }
}
