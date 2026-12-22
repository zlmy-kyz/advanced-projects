# 从综合到码流一次跑完
#   vivado -mode batch -source fpga/build.tcl -tclargs w=3 div8=80 place=ExtraNetDelay_high baud=921600
# 默认 ExtraNetDelay_high：三发 100MHz 下 Explore 差 0.12 ns 过不了；ExtraTimingOpt 会让 Vivado 2019.2 崩溃
source [file join [file dirname [file normalize [info script]]] flow.tcl]
array set A {w 3 div8 80 place ExtraNetDelay_high baud 921600}
foreach a $argv { if {[regexp {^(\w+)=(.*)$} $a -> k v]} { set A($k) $v } }
ap_synth $A(w) $A(div8) $A(baud)
ap_impl $A(place)
ap_report
ap_bit
