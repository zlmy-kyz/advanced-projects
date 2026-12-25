proc latency {} {
  set all [all_registers -clock_pins]; set S {}; set G {}; set F {}
  foreach p $all { set n [get_full_name $p]; if {[string match */A_CLK $n]} { lappend S $p } elseif {[string match *clk_c* [get_full_name [get_nets -of_objects $p]]]} { lappend F $p } else { lappend G $p } }
  set I [get_pins -of_objects [get_cells -filter "ref_name=~CGX*" *] -filter "name==CK"]
  foreach {n pins} [list SRAM $S gate $I flop $F gated $G] {
    set v {}; foreach p $pins { catch { set a [get_property $p arrival_max_rise]; if {$a ne "" && [string is double $a] && $a < 1e6} { lappend v $a } } }
    if {[llength $v]} { set v [lsort -real $v]; set k [llength $v]; set s 0; foreach x $v { set s [expr $s+$x] }
      puts [format "PNR clock arrival (slow) %-5s n=%-6d min %.3f  5%% %.3f  avg %.3f  95%% %.3f  max %.3f" $n $k [lindex $v 0] [lindex $v [expr $k/20]] [expr $s/$k] [lindex $v [expr $k*19/20]] [lindex $v end]] }
  }
}
