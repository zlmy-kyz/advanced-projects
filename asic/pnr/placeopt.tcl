# buffers inserted for an older placement end up as useless chains: drop them all and buffer again for the new one
proc rebuf {} { remove_buffers ; estimate_parasitics -placement ; repair_design -slew_margin 10 -cap_margin 10 }
proc legal {} { detailed_placement ; estimate_parasitics -placement }
proc fixt {tns} { catch { repair_timing -setup -setup_margin 0.0 -repair_tns $tns } m ; puts "repair_timing: $m" ; legal }
