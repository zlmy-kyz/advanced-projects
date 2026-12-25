# original (tight) guides of every net that was in one of the violation reports: $run/orig_guides.txt, from grt.odb
set run $::env(RUN); read_db $run/grt.odb; set block [ord::get_db_block]; array set bad {}
foreach r $::env(REPORTS) { set f [open $run/$r]; foreach {m n} [regexp -all -inline {net:(\S+)} [read $f]] { set bad($n) 1 }; close $f }
set o [open $run/orig_guides.txt w]; set c 0
foreach n [array names bad] { set d [$block findNet $n]; if {$d eq "NULL" || [$d getSigType] in {POWER GROUND}} continue; incr c
  foreach g [$d getGuides] { set r [$g getBox]; puts $o "$n [[$g getLayer] getName] [[$g getViaLayer] getName] [$r xMin] [$r yMin] [$r xMax] [$r yMax]" } }
close $o; puts "PNR guides of $c nets saved"; exit
