# 建一个图形界面工程，方便看原理图和波形：vivado -source fpga/project.tcl
source [file join [file dirname [file normalize [info script]]] flow.tcl]
create_project ap [file join $AP_ROOT build vivado gui] -part $AP_PART -force
add_files [glob [file join $AP_ROOT rtl/core/*.sv] [file join $AP_ROOT rtl/soc/*.sv] [file join $AP_ROOT rtl/nice/*.sv] [file join $AP_ROOT fpga/fpga_top.sv] [file join $AP_ROOT fpga/init/*.mem]]
add_files -fileset constrs_1 [file join $AP_ROOT fpga/pynq_z2.xdc]
add_files -fileset sim_1 [file join $AP_ROOT sim/tb_smoke.sv]
set_property verilog_define {ISSUE_W=3 TCM_INIT=1} [get_filesets sources_1]
set_property verilog_define {ISSUE_W=3 TCM_INIT=1} [get_filesets sim_1]
set_property top fpga_top [get_filesets sources_1]
set_property top tb_smoke [get_filesets sim_1]
update_compile_order -fileset sources_1
