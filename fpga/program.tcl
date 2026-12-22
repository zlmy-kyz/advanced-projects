# 下载码流：vivado -mode batch -source fpga/program.tcl -tclargs build/vivado/w3_div80/top.bit
source [file join [file dirname [file normalize [info script]]] flow.tcl]
if {[llength $argv] < 1} { error "要给出 .bit 文件的路径" }
ap_program [file normalize [lindex $argv 0]]
