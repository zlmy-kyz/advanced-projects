# clock tree, three branches of the same clock:
#   clk -> u_cm.u_b -> clk_m : 28 SRAMs, short, so they see the edge first
#   clk -> ND delay cells -> u_ci.u_b -> clk_i : clock gates (each drives its 16 flops directly, see gates.tcl)
#   clk -> NF delay cells -> u_cd.u_b -> clk_c : flops without a gate
# env: ND, NF (delay cells before each branch, one shared chain), CS / CD (sink cluster size / diameter), BIG (gated nets with more sinks than this get their own tree)
source pnr/common.tcl
read_corners ; read_db $run/place.odb ; dont_use ; constrain ; rc ; set_propagated_clock [all_clocks]
proc opt {n d} { return [expr {[info exists ::env($n)] ? $::env($n) : $d}] }
set ND [opt ND 1] ; set NF [opt NF 1] ; set CS [opt CS 30] ; set CD [opt CD 90] ; set BIG [opt BIG 40]
unset_dont_touch [get_cells {u_cd.* u_cm.*}]
set blk [ord::get_db_block]
proc dbname {n} { return [string map {\[ \\\[ \] \\\]} $n] }
proc iterm {i p} { set x [$::blk findInst [dbname $i]]; if {$x eq "NULL"} { error "no inst $i" }; return [$x findITerm $p] }
proc mk {name cell in {out ""}} {                ;# new cell: input on net $in, output on net $out (created if it does not exist)
  set i [odb::dbInst_create $::blk [[ord::get_db] findMaster $cell] $name] ; foreach p {VDD VSS} { [$i findITerm $p] connect [$::blk findNet $p] }
  [$i findITerm A] connect $in ; set n [$::blk findNet $out] ; if {$n eq "NULL"} { set n [odb::dbNet_create $::blk $out] ; $n setSigType CLOCK } ; [$i findITerm Y] connect $n ; return $i }
set nclk [$blk findNet clk]
# where the branches start: chip centre. Two repeaters on the long wire from the pin, common to all branches, so they add no skew
set dbu [$blk getDbUnitsPerMicron] ; set bb [$blk getDieArea] ; set cx [expr {([$bb xMin]+[$bb xMax])/2}] ; set cy [expr {([$bb yMin]+[$bb yMax])/2}]
set px $cx ; set py [$bb yMax] ; foreach t [$nclk getBTerms] { set b [$t getBBox]; set px [expr {([$b xMin]+[$b xMax])/2}]; set py [expr {([$b yMin]+[$b yMax])/2}] }
proc put {i x y} { $i setPlacementStatus PLACED ; $i setLocation [expr {int($x)}] [expr {int($y)}] }
set loads [$nclk getITerms] ; set prev $nclk
foreach {n f} {0 0.42 1 0.75} { put [mk "u_cr$n" BUFX16 $prev "clk_r$n"] [expr {$px+($cx-$px)*$f}] [expr {$py+($cy-$py)*$f}] ; set prev [$blk findNet "clk_r$n"] }
foreach t $loads { $t disconnect ; $t connect $prev }
# drop the placeholder delay cells of the netlist, build the chain that is needed: ND cells, tap for the clock gates, NF more, then the flops
set a [iterm u_cd.u_b A] ; $a disconnect
for {set k 0} {[$blk findInst [dbname "u_cd.g_d\[$k\].u"]] ne "NULL"} {incr k} { odb::dbInst_destroy [$blk findInst [dbname "u_cd.g_d\[$k\].u"]] }
set s 1 ; put [$blk findInst u_cm.u_b] $cx $cy ; set tapi $prev ; set tapc $prev
for {set k 0} {$k < max($ND,$NF)} {incr k} { put [mk "u_dly$k" DLY1X2 $prev "clk_d$k"] [expr {$cx + 9*$dbu*$s}] $cy ; incr s ; set prev [$blk findNet "clk_d$k"]
  if {$k == $ND-1} { set tapi $prev } ; if {$k == $NF-1} { set tapc $prev } }
$a connect $tapc ; put [$blk findInst u_cd.u_b] [expr {$cx + 9*$dbu*$s}] $cy
put [mk u_ci BUFX16 $tapi clk_i] [expr {$cx + 9*$dbu*$s}] [expr {$cy + 2*3360}]
# one buffer right at the clock pin of every SRAM, so the edge there is sharp
set k 0 ; foreach t [[$blk findNet clk_m] getITerms] { if {[[[$t getInst] getMaster] isBlock]} {
  set b [$t getBBox] ; $t disconnect ; set i [mk "u_ckm$k" BUFX12 [$blk findNet clk_m] "clk_m$k"] ; $t connect [$blk findNet "clk_m$k"]
  set x [expr {([$b xMin]+[$b xMax])/2}] ; set y [expr {([$b yMin]+[$b yMax])/2}] ; set d [expr {12*$dbu}] ; set o [[$t getInst] getOrient]
  switch $o { R0 - MY { set y [expr {$y-$d}] } MX - R180 { set y [expr {$y+$d}] } R90 - MXR90 { set x [expr {$x+$d}] } default { set x [expr {$x-2*$d}] } }
  put $i $x $y ; incr k } }
puts "PNR SRAM clock pin buffers: $k"
# SRAM trunk by hand: bisect the pin buffers by position until a group has at most MB of them, one BUFX16 in the middle of each group.
# (the automatic tree made two nets of 5-6 mm with one driver each: 1.9 ns slew after extraction)
set MB [opt MB 7] ; set grp {}
proc bis {l} { if {[llength $l] <= $::MB} { lappend ::grp $l ; return }
  set r {} ; foreach a {1 2} { set v [lsort -integer [lmap e $l {lindex $e $a}]]; lappend r [expr {[lindex $v end]-[lindex $v 0]}] }
  set l [lsort -integer -index [expr {[lindex $r 0] >= [lindex $r 1] ? 1 : 2}] $l] ; set h [expr {[llength $l]/2}] ; bis [lrange $l 0 $h-1] ; bis [lrange $l $h end] }
set l {} ; for {set j 0} {$j < $k} {incr j} { set i [$blk findInst "u_ckm$j"] ; set b [$i getBBox] ; lappend l [list "u_ckm$j" [$b xMin] [$b yMin]] }
bis $l ; set g 0
foreach e $grp { set x [lsort -integer [lmap q $e {lindex $q 1}]] ; set y [lsort -integer [lmap q $e {lindex $q 2}]]
  set mx [expr {([lindex $x 0]+[lindex $x end])/2}] ; set my [expr {([lindex $y 0]+[lindex $y end])/2}] ; set f 0.75
  put [mk "u_ckg$g" BUFX16 [$blk findNet clk_m] "clk_g$g"] [expr {$cx+($mx-$cx)*$f}] [expr {$cy+($my-$cy)*$f}]
  foreach q $e { set t [iterm [lindex $q 0] A] ; $t disconnect ; $t connect [$blk findNet "clk_g$g"] } ; incr g }
puts "PNR SRAM trunk groups: $g"
set ni [$blk findNet clk_i]
set nc [$blk findNet clk_c] ; set ng 0 ; set big {}
foreach t [$nc getITerms] { if {[string match CGX* [[[$t getInst] getMaster] getName]]} { set i [$t getInst]; $t disconnect; $t connect $ni; incr ng
  set o [[$i findITerm ECK] getNet]; if {[llength [$o getITerms]] - 1 > $BIG} { lappend big [$o getName] } } }
puts "PNR clock gates moved to clk_i: $ng, gated nets with more than $BIG sinks: [llength $big]"
set_cts_config -wire_unit 20 -distance_between_buffers 200 -clustering_exponent 1 -clustering_unbalance_ratio 0.6
clock_tree_synthesis -clk_nets "clk_i clk_c $big" -buf_list {BUFX8 BUFX12 BUFX16} -root_buf BUFX16 -sink_clustering_enable -sink_clustering_size $CS -sink_clustering_max_diameter $CD \
  -macro_clustering_size 1 -macro_clustering_max_diameter 300 -no_insertion_delay
set_dont_touch [get_cells {u_cd.* u_cm.* u_ci u_cr* u_dly* u_ckm* u_ckg*}]
detailed_placement ; estimate_parasitics -placement
source pnr/latency.tcl ; latency
report cts
write_db $run/cts2.odb
exit
