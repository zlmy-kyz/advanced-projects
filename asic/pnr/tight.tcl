# sourced by 33_local with TIGHT=1: put the original guides back on the nets that were widened before (except the detoured ones), so that the
# router's "guides tiles" / "stubborn tiles" rounds work on small areas (seconds) again
array set og {}; set f [open $run/orig_guides.txt]; while {[gets $f l]>=0} { set w [split $l " "]; lappend og([lindex $w 0]) [lrange $w 1 end] }; close $f
set skip {}; if {[file exists $run/detour.txt]} { set f [open $run/detour.txt]; foreach l [split [string trim [read $f]] "\n"] { lappend skip [lindex $l 0] }; close $f }
set nt 0
foreach n [array names og] {
  if {$n in $skip} continue
  set d [$block findNet $n]; if {$d eq "NULL"} { puts "PNR tight: no net $n"; continue }; foreach g [$d getGuides] { odb::dbGuide_destroy $g }
  foreach q $og($n) { lassign $q l v a b c e; odb::dbGuide_create $d [$tech findLayer $l] [$tech findLayer $v] [odb::new_Rect $a $b $c $e] 0 }
  incr nt
}
puts "PNR original guides back on $nt nets"
