# split big clock gates by position, so that every gate drives at most $max flops next to it, directly.
# without this the clock tree tool adds 2-5 buffer levels behind the big gates (0.7 ns of spread) and moves the gates away from their enable logic
proc bisect_n {l k} { if {$k <= 1} { return [list $l] }
  set r {} ; foreach a {1 2} { set v [lsort -integer [lmap e $l {lindex $e $a}]] ; lappend r [expr {[lindex $v end]-[lindex $v 0]}] }
  set l [lsort -integer -index [expr {[lindex $r 0] >= [lindex $r 1] ? 1 : 2}] $l] ; set k1 [expr {$k/2}] ; set h [expr {[llength $l]*$k1/$k}]
  return [concat [bisect_n [lrange $l 0 $h-1] $k1] [bisect_n [lrange $l $h end] [expr {$k-$k1}]]] }
proc hp {g} { set r 0 ; foreach a {1 2} { set v [lsort -integer [lmap e $g {lindex $e $a}]] ; incr r [expr {[lindex $v end]-[lindex $v 0]}] } ; return $r }
proc tight {g lim} { if {[llength $g] < 2 || [hp $g] <= $lim} { return [list $g] } ; return [concat {*}[lmap x [bisect_n $g 2] { tight $x $lim }]] }
# can be called again after the flops have moved: gates made from the same original (name, name_sp1, ...) are pooled and grouped anew.
# their enable nets must be the same net, so strip buffers first. span: largest half-perimeter of a group, um
proc split_gates {max {span 260}} {
  set blk [ord::get_db_block] ; set dbu [$blk getDbUnitsPerMicron] ; array set F {}
  foreach i [$blk getInsts] { if {[string match CGX* [[$i getMaster] getName]]} { set n [$i getName] ; set base [regsub {_sp[0-9]+$} $n {}] ; if {$n eq $base} { set F($base) [linsert [expr {[info exists F($base)] ? $F($base) : {}}] 0 $i] } else { lappend F($base) $i } } }
  set tot 0 ; set h {}
  foreach base [lsort [array names F]] {
    set i [lindex $F($base) 0] ; set l {} ; set e0 [[[$i findITerm E] getNet] getName]
    foreach q $F($base) { if {[[[$q findITerm E] getNet] getName] ne $e0} { error "enable of [$q getName] differs from $base" }
      set o [[$q findITerm ECK] getNet] ; if {$o eq "NULL"} continue
      foreach t [$o getITerms] { if {[$t isInputSignal]} { set b [[$t getInst] getBBox] ; lappend l [list $t [$b xMin] [$b yMin]] } } }
    set n [llength $l] ; if {$n == 0} continue
    set G [concat {*}[lmap g [bisect_n $l [expr {($n+$max-1)/$max}]] { tight $g [expr {$span*$dbu}] }]]
    set j 0 ; set k 1 ; foreach g $G {
      set sx 0 ; set sy 0 ; foreach e $g { incr sx [lindex $e 1] ; incr sy [lindex $e 2] } ; set m [llength $g]
      if {$j < [llength $F($base)]} { set c [lindex $F($base) $j] } else {
        while {[$blk findInst [string map {\[ \\\[ \] \\\]} "${base}_sp$k"]] ne "NULL"} { incr k }
        set nm "${base}_sp$k" ; set c [odb::dbInst_create $blk [$i getMaster] $nm]
        foreach t [$i getITerms] { set p [[$t getMTerm] getName] ; if {$p ne "ECK" && [$t getNet] ne "NULL"} { [$c findITerm $p] connect [$t getNet] } }
        set w [odb::dbNet_create $blk "${nm}_ck"] ; $w setSigType CLOCK ; [$c findITerm ECK] connect $w }
      set w [[$c findITerm ECK] getNet]
      foreach e $g { if {[[[lindex $e 0] getNet] getName] ne [$w getName]} { [lindex $e 0] disconnect ; [lindex $e 0] connect $w } }
      $c setPlacementStatus PLACED ; $c setLocation [expr {$sx/$m}] [expr {$sy/$m}] ; incr j ; incr tot ; lappend h [expr {[hp $g]/$dbu}] }
    foreach c [lrange $F($base) $j end] { set w [[$c findITerm ECK] getNet] ; odb::dbInst_destroy $c ; odb::dbNet_destroy $w }
  }
  set h [lsort -real $h] ; puts "PNR clock gates: [array size F] originals, now $tot, at most $max flops each, group half-perimeter median [lindex $h [expr {$tot/2}]] max [lindex $h end] um"
}
# planned arrival of the clock gates before the tree exists: GLEAD ns before the flops they drive
proc plan_gates {} { set d [expr {[info exists ::env(GLEAD)] ? $::env(GLEAD) : 0.55}] ; set_clock_latency [expr {$::SKEW-$d}] [get_pins -of_objects [get_cells -filter "ref_name=~CGX*" *] -filter "name==CK"] }
