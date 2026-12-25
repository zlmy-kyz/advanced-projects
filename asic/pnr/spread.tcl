# sourced by 33_local with SPREAD=1: in a window around every violation, share the free sites of each row evenly between its cells (order kept).
# Macros, taps and everything on a clock net stay where they are. All nets of the moved cells join the list to be routed again.
set mg [expr {round($dbu*([info exists ::env(MARGIN)] ? $::env(MARGIN) : 8.0))}]; set site [expr {round(0.42*$dbu)}]
set win {}
foreach {m x1 y1 x2 y2} [regexp -all -inline {bbox = \(([\d.]+), ([\d.]+)\) - \(([\d.]+), ([\d.]+)\)} $txt] {
  lappend win [list [expr {round($x1*$dbu)-$mg}] [expr {round($y1*$dbu)-$mg/2}] [expr {round($x2*$dbu)+$mg}] [expr {round($y2*$dbu)+$mg/2}]]
}
# merge overlapping windows
set go 1
while {$go} { set go 0; set out {}
  foreach w $win { lassign $w a b c d; set k 0; set done 0
    foreach o $out { lassign $o e f g h; if {$a<=$g && $c>=$e && $b<=$h && $d>=$f} { lset out $k [list [expr {min($a,$e)}] [expr {min($b,$f)}] [expr {max($c,$g)}] [expr {max($d,$h)}]]; set done 1; set go 1; break }; incr k }
    if {!$done} { lappend out $w } }
  set win $out }
array set rows {}
set core [$block getCoreArea]
foreach i [$block getInsts] {
  set r [$i getBBox]; set x1 [$r xMin]; set x2 [$r xMax]; set y1 [$r yMin]; set y2 [$r yMax]; set k 0
  foreach w $win { lassign $w a b c d
    if {$x2>$a && $x1<$c && $y2>$b && $y1<$d} {
      if {[[$i getMaster] isBlock]} { set fx 1; for {set y [$core yMin]} {$y<[$core yMax]} {incr y 3360} { if {$y<$y2 && $y+3360>$y1 && $y+3360>$b && $y<$d} { lappend rows($k,$y) [list $x1 $x2 1 $i] } }; break }
      set fx [expr {[$i getPlacementStatus] in {LOCKED FIRM COVER} || $x1<$a || $x2>$c}]
      foreach t [$i getITerms] { set n [$t getNet]; if {$n ne "NULL" && [$n getSigType] eq "CLOCK"} { set fx 1 } }
      lappend rows($k,$y1) [list $x1 $x2 $fx $i]; break }
    incr k }
}
set moved 0; set maxd 0; array set add {}
foreach key [array names rows] {
  set k [lindex [split $key ,] 0]; lassign [lindex $win $k] a b c d
  set lst [lsort -integer -index 0 $rows($key)]; set x0 [$core xMin]
  set a [expr {$x0+int(ceil(double($a-$x0)/$site))*$site}]; set c [expr {min([$core xMax],$x0+int(floor(double($c-$x0)/$site))*$site)}]
  lappend lst [list $c $c 1 end]; set left $a; set grp {}
  foreach e $lst { lassign $e p q fx i
    if {!$fx} { lappend grp $e; continue }
    if {[llength $grp]} {
      set used 0; foreach g $grp { incr used [expr {[lindex $g 1]-[lindex $g 0]}] }
      set right [expr {max($p,[lindex $grp end 1])}]; set lft [expr {min($left,[lindex $grp 0 0])}]
      set free [expr {($right-$lft-$used)/$site}]; set ng1 [expr {[llength $grp]+1}]; set x $lft; set j 0; set given 0
      foreach g $grp { incr j; set want [expr {$free*$j/$ng1}]; incr x [expr {($want-$given)*$site}]; set given $want
        set in [lindex $g 3]; set dx [expr {abs($x-[lindex $g 0])}]
        if {$dx>0} { incr moved; set maxd [expr {max($maxd,$dx)}]; lassign [$in getLocation] - yy; set st [$in getPlacementStatus]; $in setPlacementStatus PLACED; $in setLocation $x $yy; $in setPlacementStatus $st
          foreach t [$in getITerms] { set n [$t getNet]; if {$n ne "NULL" && [$n getSigType] ni {POWER GROUND}} { set add([$n getName]) 1 } } }
        incr x [expr {[lindex $g 1]-[lindex $g 0]}] }
    }
    set left [expr {max($left,$q)}]; set grp {}
  }
}
set have {}; foreach d $nets { lappend have [$d getName] }
set extra 0; foreach n [array names add] { if {$n ni $have} { lappend nets [$block findNet $n]; incr extra } }
puts [format "PNR spread: %d windows, %d cells moved, at most %.2f um, %d more nets to route" [llength $win] $moved [expr {double($maxd)/$dbu}] $extra]
check_placement -verbose
