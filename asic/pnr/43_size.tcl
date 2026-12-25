# greedy resizing on the routed design with the extracted parasitics: walk the worst slow-corner path, try every drive strength of each gate on it,
# keep the swap that helps most. Writes "size <inst> <master>" lines for eco.tcl to $run/$OUT. Flops, clock cells and macros are left alone.
source pnr/common.tcl
set c slow; set L [list $R/ez130_8t/lib/ez130_8t_$EZ($c).lib.gz]; foreach m $SRAMS { lappend L $R/sg13g2_sram/lib/${m}_$SR($c).lib.gz }; foreach f $L { read_liberty $f }
read_db $run/$::env(ODB); read_spef -name nom $run/pre.spef; define_scene slow -liberty $L -spef nom
constrain ; set_propagated_clock [all_clocks]
set block [ord::get_db_block]; array set fam {}
foreach l [[ord::get_db] getLibs] { foreach m [$l getMasters] { if {[regexp {^(.*)X(\d+)$} [$m getName] - b n] && ![regexp {^(CG|DFF|LAT|TBUF|TINV|DLY|ANTENNA|DECAP|FILL|TIE)} $b]} { lappend fam($b) $n } } }
proc wns {} { return [worst_slack -max] }
proc tns {} { return [total_negative_slack -max] }
set t0 [clock seconds]; set budget $::env(SECS); set tabu {}; set n0 [wns]; puts [format "PNR size: start wns %.4f tns %.2f" $n0 [tns]]
array set final {}; array set orig {}; set it 0; set stuck 0
# INIT: swaps found earlier. BAL=1: per macro, resize its own clock buffer (u_ckm*) so that the slack into and out of the macro is even (useful skew)
if {[info exists ::env(INIT)]} { set f [open $run/$::env(INIT)]; foreach l [split [string trim [read $f]] "\n"] { lassign [split $l " "] a in m; set orig($in) [get_property [get_cells $in] ref_name]; replace_cell [get_cells $in] $m; set final($in) $m }; close $f; puts [format "PNR size: with $::env(INIT) wns %.4f tns %.2f" [wns] [tns]] }
proc slewof {k} { foreach q {actual_max_transition actual_transition_max actual_rise_transition_max actual_rise_slew actual_rise_max_slew slew_max actual_slew_max} { if {![catch {get_property $k $q} v] && [string is double -strict $v]} { return $v } }; return -1 }
proc io_slack {i} { set wi 99; set wo 99
  foreach p [get_pins -of_objects $i] { set q [get_full_name $p]; if {[string match "*CLK*" $q]} continue; set s [get_property $p slack_max]; if {![string is double -strict $s]} continue
    if {[string match "*DOUT*" $q]} { if {$s<$wo} { set wo $s } } elseif {$s<$wi} { set wi $s } }
  return [list $wi $wo] }
if {[info exists ::env(BAL)]} {
  unset_dont_touch [get_cells u_ckm*]
  foreach k [macro_ck] {
    set i [get_cells -of_objects $k]; set drv ""; foreach p [get_pins -of_objects [get_nets -of_objects $k]] { if {[get_property $p direction] eq "output"} { set drv [get_cells -of_objects $p] } }
    set dn [get_full_name $drv]; set ref [get_property $drv ref_name]; lassign [io_slack $i] a b; if {$a>=0 || $b<=$a+0.04} continue
    set bm [expr {min($a,$b)}]; set best $ref; set txt ""
    foreach z {8 6 4 3 2 1} { replace_cell $drv BUFX$z; lassign [io_slack $i] a2 b2; set sl [slewof $k]; append txt [format " X%d:%.3f/%.3f/%.2f" $z $a2 $b2 $sl]
      if {$sl<0.45 && min($a2,$b2)>$bm+0.005} { set bm [expr {min($a2,$b2)}]; set best BUFX$z } }
    replace_cell $drv $best; puts [format "PNR bal %s %s was %.3f/%.3f -> %s min %.3f |%s" $dn [get_full_name $i] $a $b $best $bm $txt]
    if {$best ne $ref} { set orig($dn) $ref; set final($dn) $best }
  }
  puts [format "PNR size: after balancing wns %.4f tns %.2f" [wns] [tns]]
}
while {[clock seconds]-$t0 < $budget && $stuck < [expr {[info exists ::env(PATHS)] ? $::env(PATHS) : 6}]} {
  incr it; set w0 [wns]; set s0 [tns]
  set p [lindex [find_timing_paths -path_delay max -group_path_count [expr {$stuck+1}]] $stuck]; if {$p eq ""} break
  set best {}; set bg 0; array unset seen
  foreach pt [get_property $p points] {
    set pin [get_property $pt pin]; set inst [get_cells -of_objects $pin]; if {$inst eq ""} continue
    set in [get_full_name $inst]; if {[info exists seen($in)]} continue; set seen($in) 1
    set ref [get_property $inst ref_name]; if {![regexp {^(.*)X(\d+)$} $ref - b n] || ![info exists fam($b)]} continue
    foreach k [lsort -integer $fam($b)] {
      if {$k==$n || $k>6*$n || $n>4*$k || $k>32 || "$in $k" in $tabu} continue
      if {[catch {replace_cell $inst ${b}X$k}]} continue
      set w [wns]; set g [expr {($w-$w0)+0.002*([tns]-$s0)}]
      if {$w>=$w0-0.0001 && $g>$bg+0.0005} { set bg $g; set best [list $in ${b}X$k $ref $w] }
      replace_cell $inst $ref
    }
  }
  if {$best eq ""} { incr stuck; continue }
  lassign $best in m ref w; replace_cell [get_cells $in] $m; if {![info exists orig($in)]} { set orig($in) $ref }; set final($in) $m; set stuck 0
  puts [format "PNR size %3d  %-26s %-11s -> %-11s wns %.4f tns %.2f  %d s" $it $in $ref $m [wns] [tns] [expr {[clock seconds]-$t0}]]
}
set o [open $run/$::env(OUT) w]; set k 0; foreach in [array names final] { if {$final($in) ne $orig($in)} { puts $o "size $in $final($in)"; incr k } }; close $o
puts [format "PNR size: end wns %.4f tns %.2f, %d cells, %d steps" [wns] [tns] $k $it]
exit
