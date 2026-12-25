# sourced by 33_local: nets that global routing sent straight over the unrotated macros of the upper TAGE row. Nothing vertical fits there
# (Metal1-4 are blocked by the macro, Metal5 is cut by the supply straps), so their guides are replaced by a way through the slits between the macros.
# $run/detour.txt: one "net slit" per line, slit = left | gap1 | gap2
set f [open $run/detour.txt]; set det {}; foreach l [split [string trim [read $f]] "\n"] { lappend det $l }; close $f
array set slit {left {1593.9 1612.8} gap1 {1852.2 1864.8} gap2 {2091.6 2104.2}}
proc addg {d x1 y1 x2 y2 layers} { global tech dbu ng; foreach l $layers { set lay [$tech findLayer $l]; odb::dbGuide_create $d $lay $lay [odb::new_Rect [expr {round($x1*$dbu)}] [expr {round($y1*$dbu)}] [expr {round($x2*$dbu)}] [expr {round($y2*$dbu)}]] 0; incr ng } }
set detoured {}
foreach l $det {
  lassign $l n s; set d [$block findNet $n]; if {$d eq "NULL"} { puts "PNR detour: no net $n"; continue }
  lassign $slit($s) sx1 sx2
  if {[$d getWire] ne "NULL"} { odb::dbWire_destroy [$d getWire] }
  set lo [list $sx1 $sx2]; set hi [list $sx1 $sx2]; set ylo 1713.6; set gone 0
  foreach g [$d getGuides] {
    set r [$g getBox]; foreach {k v} [list x1 [$r xMin] y1 [$r yMin] x2 [$r xMax] y2 [$r yMax]] { set $k [expr {double($v)/$dbu}] }
    if {$x2>1614 && $x1<2340 && $y2>1716 && $y1<1950} { odb::dbGuide_destroy $g; incr gone; continue }
    # low side: whatever stays below the macros (or left of them), high side: whatever stays above
    if {$y2<=1716 && $y2>1640} { lappend lo $x1 $x2 } elseif {$y1>=1950 && $y1<2010} { lappend hi $x1 $x2 } elseif {$x2<=1614} { set ylo [expr {min($ylo,$y1)}] }
  }
  foreach it [$d getITerms] { set r [$it getBBox]; set x [expr {double([$r xMin])/$dbu}]; set y [expr {double([$r yMin])/$dbu}]; if {$y>=1950 && $y<2010} { lappend hi $x } elseif {$y<1716 && $y>1640} { lappend lo $x } }
  set lo [lsort -real $lo]; set hi [lsort -real $hi]; set M {Metal2 Metal3 Metal4 Metal5}
  addg $d [lindex $lo 0] 1682.1 [lindex $lo end] 1713.6 $M
  addg $d $sx1 [expr {min($ylo,1682.1)==1682.1 ? 1682.1 : $ylo}] $sx2 1997.1 {Metal2 Metal4}
  addg $d [lindex $hi 0] 1959.3 [lindex $hi end] 1997.1 $M
  puts [format "PNR detour %s by %s: %d guides dropped, low x %.0f-%.0f, high x %.0f-%.0f" $n $s $gone [lindex $lo 0] [lindex $lo end] [lindex $hi 0] [lindex $hi end]]
  lappend detoured $n
}
