# where does the spread of the gated clock come from? one line per class of clock-gate output net
source pnr/common.tcl
read_corners ; read_db $run/cts2.odb ; dont_use ; constrain ; rc ; set_propagated_clock [all_clocks] ; estimate_parasitics -placement
source pnr/latency.tcl ; latency
array set A {} ; set blk [ord::get_db_block]
foreach i [$blk getInsts] { if {![string match CGX* [[$i getMaster] getName]]} { continue }
  set n [[$i findITerm ECK] getNet] ; set d 0 ; set b 0 ; foreach t [$n getITerms] { if {[$t isOutputSignal]} continue ; if {[string match BUF* [[[$t getInst] getMaster] getName]]} { incr b } else { incr d } }
  set bb [$n getTermBBox] ; set hp [expr {([$bb dx]+[$bb dy])/1000.0}] ; set f 0 ; set nm {}
  if {$b} { set nn $n ; while 1 { set nx "" ; foreach t [$nn getITerms] { if {[$t isInputSignal]} { set m [[$t getInst] getMaster] ; if {[string match BUF* [$m getName]]} { set nx [[[$t getInst] findITerm Y] getNet] } else { set nm $t } } } ; incr f ; if {$nx eq ""} break ; set nn $nx } } else { foreach t [$n getITerms] { if {[$t isInputSignal]} { set nm $t } } }
  if {$nm eq ""} continue
  set p [get_pins [string map {\\ {}} "[[$nm getInst] getName]/[[$nm getMTerm] getName]"]] ; if {$p eq ""} continue
  set a [get_property $p arrival_max_rise] ; set ga [get_property [get_pins [string map {\\ {}} "[$i getName]/CK"]] arrival_max_rise]
  set k [expr {$b ? "tree levels $f" : ($d<=5 ? "direct 01-05" : ($d<=10 ? "direct 06-10" : ($d<=20 ? "direct 11-20" : "direct 21+")))}]
  if {[catch {expr {$a-$ga}} dl]} continue
  lappend A($k) [list $dl $hp $d]
}
foreach k [lsort [array names A]] { set l $A($k) ; set v [lsort -real [lmap x $l {lindex $x 0}]] ; set h [lsort -real [lmap x $l {lindex $x 1}]] ; set n [llength $v]
  puts [format "PNR %-16s n=%-4d gate CK -> flop CK: min %.2f median %.2f max %.2f   net half-perimeter median %.0f max %.0f um" $k $n [lindex $v 0] [lindex $v [expr $n/2]] [lindex $v end] [lindex $h [expr $n/2]] [lindex $h end]] }
puts "PNR worst slews" ; report_check_types -scenes slow -max_slew -violators
exit
