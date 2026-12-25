# local repair after detailed routing: rip up only the nets that still have violations, give them wider guides, route them again. db $FROM -> db $TO
# DRC  = violation report of the last run (nets are taken from its srcs lines, supplies left alone)
# SPREAD=1 first spreads the cells around the violations along their rows (pnr/spread.tcl)
# TIGHT=1 puts the original guides back instead of widening them (pnr/tight.tcl)
# DETOUR=1 also applies $run/detour.txt (pnr/detour.tcl)
# GROW = how far (um) the guides are widened, on all signal layers; KEEP_OFF=1 keeps the new guides away from the macros
source pnr/common.tcl
read_corners ; read_db $run/$::env(FROM) ; dont_use ; constrain ; rc ; set_propagated_clock [all_clocks]
set_routing_layers -signal Metal2-Metal5 -clock Metal3-Metal5
set block [ord::get_db_block]; set tech [ord::get_db_tech]; set dbu [$block getDbUnitsPerMicron]
set grow [expr {round($dbu*([info exists ::env(GROW)] ? $::env(GROW) : 12.6))}]; set off [expr {[info exists ::env(KEEP_OFF)] ? $::env(KEEP_OFF) : 1}]
# nets named in the report
set f [open $run/$::env(DRC)]; set txt [read $f]; close $f
array set bad {}
foreach {m n} [regexp -all -inline {net:(\S+)} $txt] { set bad($n) 1 }
set nets {}
foreach n [array names bad] {
  set d [$block findNet $n]; if {$d eq "NULL"} { puts "PNR no such net: $n"; continue }
  if {[$d getSigType] in {POWER GROUND}} { continue }
  lappend nets $d
}
if {[info exists ::env(SPREAD)] && $::env(SPREAD)} { source pnr/spread.tcl }
set mac {}; foreach i [$block getInsts] { if {[[$i getMaster] isBlock]} { set b [$i getBBox]; lappend mac [list [$b xMin] [$b yMin] [$b xMax] [$b yMax]] } }
# cut a box back to outside the macros, on the side that loses least; empty list when nothing is left
proc clip {x1 y1 x2 y2} {
  global mac
  foreach m $mac {
    lassign $m a b c d; if {!($x1<$c && $x2>$a && $y1<$d && $y2>$b)} { continue }
    set o [lindex [lsort -integer -index 0 [list [list [expr {$x2-$a}] 0] [list [expr {$c-$x1}] 1] [list [expr {$y2-$b}] 2] [list [expr {$d-$y1}] 3]]] 0 1]
    switch $o { 0 {set x2 $a} 1 {set x1 $c} 2 {set y2 $b} 3 {set y1 $d} }
    if {$x2<=$x1 || $y2<=$y1} { return {} }
  }
  return [list $x1 $y1 $x2 $y2]
}
set ng 0; set detoured {}
if {[info exists ::env(DETOUR)] && $::env(DETOUR)} { source pnr/detour.tcl }
set tight [expr {[info exists ::env(TIGHT)] && $::env(TIGHT)}]; if {$tight} { source pnr/tight.tcl }
foreach d $nets {
  if {[$d getName] in $detoured} { continue }
  if {[$d getWire] ne "NULL"} { odb::dbWire_destroy [$d getWire] }
  if {$tight} { continue }
  set bx {}; foreach g [$d getGuides] { set r [$g getBox]; lappend bx [list [$r xMin] [$r yMin] [$r xMax] [$r yMax]] }
  foreach b [lsort -unique $bx] {
    lassign $b x1 y1 x2 y2
    set x1 [expr {$x1-$grow}]; set y1 [expr {$y1-$grow}]; set x2 [expr {$x2+$grow}]; set y2 [expr {$y2+$grow}]
    if {$off} { set q [clip $x1 $y1 $x2 $y2]; if {$q eq ""} { continue }; lassign $q x1 y1 x2 y2 }
    set r [odb::new_Rect $x1 $y1 $x2 $y2]
    foreach l {Metal2 Metal3 Metal4 Metal5} { set lay [$tech findLayer $l]; odb::dbGuide_create $d $lay $lay $r 0; incr ng }
  }
}
puts "PNR ripped [llength $nets] nets, added $ng guides"
detailed_route -output_drc $run/$::env(TO).drc -verbose 1 -droute_end_iter [expr {[info exists ::env(ITER)] ? $::env(ITER) : 20}]
write_db $run/$::env(TO)
puts "PNR local: left [regexp -all -line {^violation type} [expr {[file exists $run/$::env(TO).drc] ? [read [open $run/$::env(TO).drc]] : {}}]]"
exit
