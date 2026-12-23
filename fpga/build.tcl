# 从综合到码流一次跑完
#   vivado -mode batch -source fpga/build.tcl -tclargs w=3 div8=50 flow=close place=Explore over=0.125 baud=921600
# flow=close：用时钟偏差收敛（skew.tcl，高频用，约 50 分钟）；flow=impl：普通布局布线（低频用，十几分钟）。
# 默认参数就是 160 MHz 交付版用的。ExtraTimingOpt 会让 Vivado 2019.2 崩溃，不要用
if {[encoding system] ne "utf-8" && ![info exists BUILD_UTF8]} { set BUILD_UTF8 1; source -encoding utf-8 [info script]; return }      ;# 见 flow.tcl 开头
source [file join [file dirname [file normalize [info script]]] flow.tcl]
array set A {w 3 div8 50 flow close place Explore over 0.125 baud 921600}
foreach a $argv { if {[regexp {^(\w+)=(.*)$} $a -> k v]} { set A($k) $v } }
ap_synth $A(w) $A(div8) $A(baud)
if {$A(flow) eq "close"} { ap_close $A(place) $A(over) } else { ap_impl $A(place) }
ap_report
# 时序没过就不出码流，免得误用
if {[ap_wns] < 0 || [ap_wns min] < 0} { puts "AP: 没有收敛，不出码流。换布局策略或裕量再试（ap_sweep），或者用 ap_fmax 降一点频率"; exit 1 }
ap_bit
