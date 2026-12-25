# one tie cell per group of at most $max constant pins of the same macro (repair_tie_fanout makes one per pin: 2700 cells right in the channels in front of the SRAM pins)
proc share_ties {max} {
  set blk [ord::get_db_block] ; set db [ord::get_db] ; set made 0 ; set loads 0
  foreach {cell key} {TIEHI hi TIELO lo} {
    set m [$db findMaster $cell] ; set L {} ; set old {}
    foreach i [$blk getInsts] { if {[[$i getMaster] getName] eq $cell} { lappend old $i ; set n [[$i findITerm Y] getNet] ; if {$n eq "NULL"} continue
      foreach t [$n getITerms] { if {[$t isInputSignal]} { set b [$t getBBox] ; lappend L [list $t [$b xMin] [$b yMin] [[$t getInst] getName]] } }
      foreach t [$n getBTerms] { error "constant drives port [$t getName]" } } }
    array unset M ; foreach e $L { set k [lindex $e 3] ; if {![[[[lindex $e 0] getInst] getMaster] isBlock]} { set k std } ; lappend M($k) $e }
    foreach e $L { [lindex $e 0] disconnect }
    foreach i $old { set n [[$i findITerm Y] getNet] ; odb::dbInst_destroy $i ; if {$n ne "NULL"} { odb::dbNet_destroy $n } }
    foreach k [lsort [array names M]] { set l $M($k) ; incr loads [llength $l]
      foreach g [bisect_n $l [expr {([llength $l]+$max-1)/$max}]] {
        while {[$blk findInst "u_tie_${key}_$made"] ne "NULL"} { incr made }
        set c [odb::dbInst_create $blk $m "u_tie_${key}_$made"] ; set w [odb::dbNet_create $blk "tie_${key}_$made"] ; [$c findITerm Y] connect $w
        foreach p {VDD VSS} { [$c findITerm $p] connect [$blk findNet $p] }
        set sx 0 ; set sy 0 ; foreach e $g { [lindex $e 0] connect $w ; incr sx [lindex $e 1] ; incr sy [lindex $e 2] }
        $c setPlacementStatus PLACED ; $c setLocation [expr {$sx/[llength $g]}] [expr {$sy/[llength $g]}] ; incr made } }
  }
  puts "PNR tie cells: $made for $loads constant pins"
}
