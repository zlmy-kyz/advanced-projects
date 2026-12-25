# sourced by 35_eco. Post-route netlist edits on a routed database without fillers. $run/eco.txt, one per line:
#   size <inst> <master>          swap the cell for a stronger one, move it to the nearest gap if it no longer fits
#   diode <inst>/<pin>           add an antenna diode in the nearest gap to the pin
#   lift <inst>/<pin>            antenna on Metal2: a long Metal2 wire hangs on the pin and the diode only joins through Metal3. Move the long
#                                vertical guides of the net to Metal4, Metal2 stays only around the pins
#   lift <inst>/<pin> Metal3     the same for a long (horizontal) Metal3 wire: its guides move to Metal5
#   trim <inst>/<pin> <k>        net of this pin: keep only the k diodes nearest to every sink, delete the rest
#   buf  <inst>/<pin> <master> <f> put a buffer at fraction f of the way from the driver to the sinks and move all sinks behind it
#   hold <inst>/<pin> <master> [<master>] put delay cells right in front of this one pin; the other sinks of the net stay where they are
# Touched nets lose their wires and keep (widened by one g-cell) guides; detailed_route then routes only those.
set site 420; set rh 3360; set core [$block getCoreArea]; set cx0 [$core xMin]; set cy0 [$core yMin]
array set byname {}; array set rowocc {}
proc occ_add {i} { global rowocc rh; set r [$i getBBox]; for {set y [$r yMin]} {$y<[$r yMax]} {incr y $rh} { lappend rowocc($y) [list [$r xMin] [$r xMax] [$i getName]] } }
foreach i [$block getInsts] { set byname([string map {\\ {}} [$i getName]]) $i
  if {[[$i getMaster] isBlock]} { set r [$i getBBox]; for {set y $cy0} {$y<[$core yMax]} {incr y $rh} { if {$y+$rh>[$r yMin]-2000 && $y<[$r yMax]+2000} { lappend rowocc($y) [list [expr {[$r xMin]-2000}] [expr {[$r xMax]+2000}] [$i getName]] } } } else { occ_add $i } }
# rows are cut around the macros: everything outside a row counts as occupied
array set rspan {}; foreach r [$block getRows] { set q [$r getBBox]; lappend rspan([$q yMin]) [list [$q xMin] [$q xMax]] }
for {set y $cy0} {$y<[$core yMax]} {incr y $rh} { set p $cx0
  if {[info exists rspan($y)]} { foreach e [lsort -integer -index 0 $rspan($y)] { if {[lindex $e 0]>$p} { lappend rowocc($y) [list $p [lindex $e 0] norow] }; set p [lindex $e 1] } }
  if {$p<[$core xMax]} { lappend rowocc($y) [list $p [$core xMax] norow] } }
# nearest free place for a cell of width w around x,y; self is ignored
proc place_near {x y w self} { global rowocc rh cx0 cy0 core site
  set best {}; set bd 1e18; set y0 [expr {$cy0+round(double($y-$cy0)/$rh)*$rh}]
  for {set k 0} {$k<=12} {incr k} { foreach s {1 -1} { set yy [expr {$y0+$s*$k*$rh}]; if {$yy<$cy0 || $yy+$rh>[$core yMax] || $k*$rh>$bd} continue
    set l {}; if {[info exists rowocc($yy)]} { foreach e $rowocc($yy) { if {[lindex $e 2] ne $self} { lappend l $e } } }
    lappend l [list [$core xMax] [$core xMax] end]; set p $cx0
    foreach e [lsort -integer -index 0 $l] { set a [lindex $e 0]
      if {$a-$p>=$w} { set hi [expr {$a-$w}]; set c [expr {$cx0+round(double($x-$cx0)/$site)*$site}]; if {$c<$p} { set c [expr {$cx0+int(ceil(double($p-$cx0)/$site))*$site}] }; if {$c>$hi} { set c [expr {$cx0+int(floor(double($hi-$cx0)/$site))*$site}] }
        if {$c>=$p} { set d [expr {abs($c-$x)+abs($yy-$y)}]; if {$d<$bd} { set bd $d; set best [list $c $yy] } } }
      if {[lindex $e 1]>$p} { set p [lindex $e 1] } } } }
  return [concat $best [expr {round($bd)}]] }
proc put {i x y} { global block; set o R0; foreach r [$block getRows] { if {[[$r getBBox] yMin]==$y} { set o [$r getOrient]; break } }; $i setPlacementStatus PLACED; $i setOrient $o; $i setLocation $x $y; $i setPlacementStatus PLACED }
proc drop {i} { global rowocc; set r [$i getBBox]; set y [$r yMin]; set o {}; foreach e $rowocc($y) { if {[lindex $e 2] ne [$i getName]} { lappend o $e } }; set rowocc($y) $o }
array set touched {}
proc touch {n} { global touched; if {$n ne "NULL" && [$n getSigType] ni {POWER GROUND}} { set touched([$n getName]) $n } }
proc widen {n boxes} { global tech; set g 6300
  foreach b $boxes { lassign $b a c d e; set r [odb::new_Rect [expr {$a-$g}] [expr {$c-$g}] [expr {$d+$g}] [expr {$e+$g}]]; foreach l {Metal2 Metal3 Metal4 Metal5} { odb::dbGuide_create $n [$tech findLayer $l] [$tech findLayer $l] $r 0 } } }
proc copy_guides {from to} { foreach g [$from getGuides] { set r [$g getBox]; odb::dbGuide_create $to [$g getLayer] [$g getViaLayer] [odb::new_Rect [$r xMin] [$r yMin] [$r xMax] [$r yMax]] 0 } }
proc box {i} { set r [$i getBBox]; return [list [$r xMin] [$r yMin] [$r xMax] [$r yMax]] }
set neco 0; set ndio 0; set maxdio 0; set nhold 0; set maxhold 0
set f [open $run/$::env(ECO)]; set lines [split [string trim [read $f]] "\n"]; close $f
foreach l $lines {
  set w [split [string trim $l] " "]; set op [lindex $w 0]
  if {$op eq "size"} {
    set nm [lindex $w 1]; if {![info exists byname($nm)]} { puts "PNR eco: no cell $nm"; continue }
    set i $byname($nm); set m [[ord::get_db] findMaster [lindex $w 2]]; set old [box $i]; set om [[$i getMaster] getName]
    foreach t [$i getITerms] { touch [$t getNet] }
    set p [place_near [lindex $old 0] [lindex $old 1] [$m getWidth] [$i getName]]; drop $i; $i setDoNotTouch 0; $i swapMaster $m; put $i [lindex $p 0] [lindex $p 1]; occ_add $i
    foreach t [$i getITerms] { set n [$t getNet]; if {$n ne "NULL" && [$n getSigType] ni {POWER GROUND}} { widen $n [list [list [expr {min([lindex $old 0],[lindex $p 0])}] [expr {min([lindex $old 1],[lindex $p 1])}] [expr {max([lindex $old 2],[lindex $p 0]+[$m getWidth])}] [expr {max([lindex $old 3],[lindex $p 1]+$rh)}]]] } }
    puts [format "PNR eco: %s %s -> %s moved %.2f um" $nm $om [lindex $w 2] [expr {[lindex $p 2]/1000.0}]]; incr neco
  } elseif {$op eq "lift"} {
    set s [lindex $w 1]; set k [string last / $s]; set i $byname([string range $s 0 $k-1]); set pn [string range $s $k+1 end]; set t NULL
    set from [expr {[llength $w]>2 ? [lindex $w 2] : "Metal2"}]; set to [expr {$from eq "Metal2" ? {Metal3 Metal4} : {Metal4 Metal5}}]
    foreach q [$i getITerms] { if {[string map {\\ {}} [[$q getMTerm] getName]] eq $pn} { set t $q } }
    set n [$t getNet]; set nl 0; set add {}
    foreach g [$n getGuides] { set r [$g getBox]; if {[[$g getLayer] getName] eq $from && ($from eq "Metal2" ? [$r yMax]-[$r yMin] : [$r xMax]-[$r xMin])>25000} { lappend add [list [$r xMin] [$r yMin] [$r xMax] [$r yMax]]; odb::dbGuide_destroy $g; incr nl } }
    foreach b $add { lassign $b a c d e; foreach l $to { odb::dbGuide_create $n [$tech findLayer $l] [$tech findLayer $l] [odb::new_Rect $a $c $d $e] 0 } }
    foreach q [$n getITerms] { set r [$q getBBox]; foreach l [concat Metal2 $to] { odb::dbGuide_create $n [$tech findLayer $l] [$tech findLayer $l] [odb::new_Rect [expr {[$r xMin]-6300}] [expr {[$r yMin]-6300}] [expr {[$r xMax]+6300}] [expr {[$r yMax]+6300}]] 0 } }
    touch $n; incr neco; puts "PNR eco: net [$n getName]: $nl long $from guides moved to [lindex $to 1]"
  } elseif {$op eq "trim"} {
    set s [lindex $w 1]; set k [string last / $s]; set i $byname([string range $s 0 $k-1]); set pn [string range $s $k+1 end]; set t NULL
    foreach q [$i getITerms] { if {[string map {\\ {}} [[$q getMTerm] getName]] eq $pn} { set t $q } }
    set n [$t getNet]; set dio {}; set sinks {}
    foreach q [$n getITerms] { if {[string match ANTENNA* [[[$q getInst] getMaster] getName]]} { lappend dio [$q getInst] } elseif {![$q isOutputSignal]} { lappend sinks $q } }
    array unset keep
    foreach q $sinks { set r [$q getBBox]; set l2 {}; foreach d $dio { set e [$d getBBox]; lappend l2 [list [expr {abs([$r xMin]-[$e xMin])+abs([$r yMin]-[$e yMin])}] $d] }
      foreach e [lrange [lsort -integer -index 0 $l2] 0 [expr {[lindex $w 2]-1}]] { set keep([[lindex $e 1] getName]) 1 } }
    set nd 0; foreach d $dio { if {![info exists keep([$d getName])]} { drop $d; odb::dbInst_destroy $d; incr nd } }
    touch $n; incr neco; puts "PNR eco: net [$n getName] with [llength $sinks] sinks: $nd of [llength $dio] diodes removed"
  } elseif {$op eq "diode"} {
    set s [lindex $w 1]; set k [string last / $s]; set i $byname([string range $s 0 $k-1]); set pn [string range $s $k+1 end]; set t NULL
    foreach q [$i getITerms] { if {[string map {\\ {}} [[$q getMTerm] getName]] eq $pn} { set t $q } }
    set n [$t getNet]; set m [[ord::get_db] findMaster ANTENNA2]; set tb [$t getBBox]
    set p [place_near [$tb xMin] [$tb yMin] [$m getWidth] {}]; set di [odb::dbInst_create $block $m "ECOANT_${neco}_$::env(TAG)"]; put $di [lindex $p 0] [lindex $p 1]; occ_add $di
    foreach q [$di getITerms] { set mt [[$q getMTerm] getName]; if {$mt eq "VDD"} { $q connect [$block findNet VDD] } elseif {$mt eq "VSS"} { $q connect [$block findNet VSS] } elseif {$mt eq "A"} { $q connect $n } }
    lassign [box $di] a1 b1 a2 b2; widen $n [list [list [expr {min($a1,[$tb xMin])}] [expr {min($b1,[$tb yMin])}] [expr {max($a2,[$tb xMax])}] [expr {max($b2,[$tb yMax])}]]]
    touch $n; incr neco; incr ndio; set maxdio [expr {max($maxdio,[lindex $p 2])}]
  } elseif {$op eq "hold"} {
    set s [lindex $w 1]; set k [string last / $s]; set nm [string range $s 0 $k-1]; set pn [string range $s $k+1 end]
    if {![info exists byname($nm)]} { puts "PNR eco: no cell $nm"; continue }
    set t NULL; foreach q [$byname($nm) getITerms] { if {[string map {\\ {}} [[$q getMTerm] getName]] eq $pn} { set t $q } }
    set n [$t getNet]; set tb [$t getBBox]; set bx [list [$tb xMin] [$tb yMin] [$tb xMax] [$tb yMax]]; set j 0
    foreach mn [lrange $w 2 end] {
      set m [[ord::get_db] findMaster $mn]; set b [$t getBBox]; set p [place_near [$b xMin] [$b yMin] [$m getWidth] {}]
      set bi [odb::dbInst_create $block $m "hold_${neco}_${j}_$::env(TAG)"]; put $bi [lindex $p 0] [lindex $p 1]; occ_add $bi
      foreach q [$bi getITerms] { set mt [[$q getMTerm] getName]; if {$mt eq "VDD"} { $q connect [$block findNet VDD] } elseif {$mt eq "VSS"} { $q connect [$block findNet VSS] } }
      set new [odb::dbNet_create $block "hold_net_${neco}_${j}_$::env(TAG)"]; $new setSigType SIGNAL
      $t disconnect; $t connect $new; [$bi findITerm Y] connect $new; [$bi findITerm A] connect $n
      lassign [box $bi] a1 b1 a2 b2; widen $new [list [list [expr {min($a1,[$b xMin])}] [expr {min($b1,[$b yMin])}] [expr {max($a2,[$b xMax])}] [expr {max($b2,[$b yMax])}]]]
      lassign $bx c1 d1 c2 d2; set bx [list [expr {min($a1,$c1)}] [expr {min($b1,$d1)}] [expr {max($a2,$c2)}] [expr {max($b2,$d2)}]]
      touch $new; set t [$bi findITerm A]; set nhold [expr {$nhold+1}]; set maxhold [expr {max($maxhold,[lindex $p 2])}]; lappend dhold [lindex $p 2]; incr j }
    widen $n [list $bx]; touch $n; incr neco
  } elseif {$op eq "buf"} {
    set s [lindex $w 1]; set k [string last / $s]; set nm [string range $s 0 $k-1]; set pn [string range $s $k+1 end]; set i $byname($nm)
    set t NULL; foreach q [$i getITerms] { if {[string map {\\ {}} [[$q getMTerm] getName]] eq $pn} { set t $q } }
    set n [$t getNet]; set m [[ord::get_db] findMaster [lindex $w 2]]; set fr [lindex $w 3]
    set tb [$t getBBox]; set x1 [$tb xMin]; set y1 [$tb yMin]; set sx 0; set sy 0; set c 0; set sinks {}
    foreach q [$n getITerms] { if {[$q isOutputSignal]} continue; if {[[$q getInst] getName] eq [$i getName]} continue; lappend sinks $q; set r [$q getBBox]; set sx [expr {$sx+[$r xMin]}]; set sy [expr {$sy+[$r yMin]}]; incr c }
    # wanted place: the guide whose distance from the driver is closest to f times the distance of the sinks, so that the buffer sits on the old path
    set D [expr {$fr*(abs($sx/$c-$x1)+abs($sy/$c-$y1))}]; set bd 1e18; set gb {}
    foreach g [$n getGuides] { set r [$g getBox]; foreach {gx gy} [list [$r xMin] [$r yMin] [$r xMax] [$r yMax] [expr {([$r xMin]+[$r xMax])/2}] [expr {([$r yMin]+[$r yMax])/2}]] { set dd [expr {abs(abs($gx-$x1)+abs($gy-$y1)-$D)}]; if {$dd<$bd} { set bd $dd; set gb [list $gx $gy] } } }
    set p [place_near [lindex $gb 0] [lindex $gb 1] [$m getWidth] {}]
    set nn "eco_buf_${neco}_$::env(TAG)"; set bi [odb::dbInst_create $block $m $nn]; put $bi [lindex $p 0] [lindex $p 1]; occ_add $bi
    foreach q [$bi getITerms] { set mt [[$q getMTerm] getName]; if {$mt eq "VDD"} { $q connect [$block findNet VDD] } elseif {$mt eq "VSS"} { $q connect [$block findNet VSS] } }
    set new [odb::dbNet_create $block "eco_net_${neco}_$::env(TAG)"]; $new setSigType SIGNAL
    foreach q $sinks { $q disconnect; $q connect $new }
    [$bi findITerm A] connect $n; [$bi findITerm Y] connect $new; copy_guides $n $new
    lassign [box $bi] a1 b1 a2 b2; lassign $gb gx gy; set br [list [expr {min($a1,$gx)}] [expr {min($b1,$gy)}] [expr {max($a2,$gx)}] [expr {max($b2,$gy)}]]
    foreach q [list $n $new] { widen $q [list $br] }; touch $n; touch $new
    puts [format "PNR eco: buffer %s behind %s (%d sinks) at %.1f %.1f, %.2f um from the wanted place" [lindex $w 2] $s $c [expr {[lindex $p 0]/1000.0}] [expr {[lindex $p 1]/1000.0}] [expr {[lindex $p 2]/1000.0}]]; incr neco
  }
}
foreach n [array names touched] { set d $touched($n); if {[$d getWire] ne "NULL"} { odb::dbWire_destroy [$d getWire] } }
if {$ndio} { puts [format "PNR eco: %d diodes, at most %.2f um from their pin" $ndio [expr {$maxdio/1000.0}]] }
if {$nhold} { set d [lsort -integer $dhold]; puts [format "PNR eco: %d delay cells, distance to their pin: median %.1f, 90 %% %.1f, 99 %% %.1f, max %.1f um" $nhold {*}[lmap k {0.5 0.9 0.99 1} {expr {[lindex $d [expr {int($k*($nhold-1))}]]/1000.0}}]] }
puts "PNR eco: $neco edits, [array size touched] nets to route"
