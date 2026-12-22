# 从综合到码流一次跑完
#   vivado -mode batch -source fpga/build.tcl -tclargs w=3 div8=80 place=Explore baud=921600
source [file join [file dirname [file normalize [info script]]] flow.tcl]
array set A {w 3 div8 80 place Explore baud 921600}
foreach a $argv { if {[regexp {^(\w+)=(.*)$} $a -> k v]} { set A($k) $v } }
ap_synth $A(w) $A(div8) $A(baud)
ap_impl $A(place)
ap_report
ap_bit
