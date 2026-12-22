# Vivado 流程，非工程模式。两种用法：
#   1) 命令行：  vivado -mode batch -source fpga/build.tcl -tclargs w=3 div8=80
#   2) 交互 / vivado-mcp：在仓库根目录 source fpga/flow.tcl，然后一步一步调下面的过程
#        ap_synth 3 80            综合（发射宽度，CPU 频率 = 8000/div8 MHz）
#        ap_impl Explore          布局布线
#        ap_report                出报告，并在 results/vivado_summary.csv 加一行
#        ap_bit                   生成码流
#        ap_program               通过 JTAG 下载
# 所有输出在 build/vivado/w<宽度>_div<div8>/
set AP_ROOT [file normalize [file join [file dirname [info script]] ..]]
set AP_PART xc7z020clg400-1

proc ap_synth {{w 3} {div8 80} {baud 921600} {directive PerformanceOptimized}} {
  global AP_ROOT AP_PART AP_OUT AP_W AP_DIV8 AP_PLACE
  set AP_W $w; set AP_DIV8 $div8; set AP_PLACE "-"
  set AP_OUT [file join $AP_ROOT build vivado w${w}_div${div8}]
  file mkdir $AP_OUT
  catch {close_project}
  create_project -in_memory -part $AP_PART
  set_property target_language Verilog [current_project]
  # 包必须最先读
  read_verilog -sv [file join $AP_ROOT rtl core rv_pkg.sv]
  foreach d {rtl/core rtl/soc rtl/nice} {
    foreach f [lsort [glob [file join $AP_ROOT $d *.sv]]] { if {[file tail $f] ne "rv_pkg.sv"} { read_verilog -sv $f } }
  }
  read_verilog -sv [file join $AP_ROOT fpga fpga_top.sv]
  foreach b {0 1 2 3} { read_mem [file join $AP_ROOT fpga init boot_b$b.mem] }
  read_xdc [file join $AP_ROOT fpga pynq_z2.xdc]
  synth_design -top fpga_top -part $AP_PART -flatten_hierarchy rebuilt -directive $directive \
    -verilog_define ISSUE_W=$w -verilog_define TCM_INIT=1 -generic CLK_DIV8=$div8 -generic BAUD=$baud
  write_checkpoint -force [file join $AP_OUT synth.dcp]
  report_utilization -hierarchical -file [file join $AP_OUT util_synth_hier.rpt]
  report_timing_summary -max_paths 20 -file [file join $AP_OUT timing_synth.rpt]
  puts "AP: 综合完成，估计 WNS = [ap_wns] ns"
}
proc ap_wns {{type max}} {
  set p [get_timing_paths -delay_type $type -max_paths 1]
  if {[llength $p] == 0} { return 0.0 }
  return [get_property SLACK $p]
}
# place：Explore、ExtraNetDelay_high、AltSpreadLogic_high、ExtraTimingOpt、WLDrivenBlockPlacement …
proc ap_impl {{place Explore}} {
  global AP_OUT AP_PLACE
  set AP_PLACE $place
  opt_design -directive Explore
  place_design -directive $place
  phys_opt_design -directive AggressiveExplore
  if {[ap_wns] < 0} { phys_opt_design -directive AggressiveFanoutOpt }
  route_design -directive AggressiveExplore
  if {[ap_wns] < 0} { catch { phys_opt_design -directive AggressiveExplore } }
  write_checkpoint -force [file join $AP_OUT route.dcp]
  puts "AP: 布局布线完成，WNS = [ap_wns] ns，WHS = [ap_wns min] ns"
}
proc ap_num {rpt pat} { if {[regexp -line "\\|\\s*$pat\\s*\\|\\s*(\[0-9.\]+)" $rpt -> n]} { return $n } ; return "?" }
proc ap_report {} {
  global AP_ROOT AP_OUT AP_W AP_DIV8 AP_PLACE
  report_timing_summary -max_paths 10 -file [file join $AP_OUT timing_summary.rpt]
  report_timing -delay_type max -max_paths 100 -nworst 1 -sort_by group -input_pins -file [file join $AP_OUT timing_worst100.rpt]
  report_utilization -file [file join $AP_OUT util.rpt]
  report_utilization -hierarchical -file [file join $AP_OUT util_hier.rpt]
  report_cdc -file [file join $AP_OUT cdc.rpt]
  report_drc -file [file join $AP_OUT drc.rpt]
  report_high_fanout_nets -max_nets 40 -timing -file [file join $AP_OUT fanout.rpt]
  catch { report_design_analysis -logic_level_distribution -logic_level_dist_paths 1000 -file [file join $AP_OUT logic_levels.rpt] }
  catch { report_power -file [file join $AP_OUT power.rpt] }
  set u [report_utilization -return_string]
  set lut [ap_num $u {Slice LUTs\*?}]; set ff [ap_num $u {Slice Registers}]; set br [ap_num $u {Block RAM Tile}]; set dsp [ap_num $u {DSPs}]
  set per [expr {$AP_DIV8 / 8.0}]; set mhz [format %.2f [expr {1000.0 / $per}]]
  set wns [ap_wns]; set whs [ap_wns min]; set fmax [format %.1f [expr {1000.0 / ($per - $wns)}]]
  file mkdir [file join $AP_ROOT results]
  set csv [file join $AP_ROOT results vivado_summary.csv]; set new [expr {![file exists $csv]}]
  set f [open $csv a]
  if {$new} { puts $f "issue_width,target_mhz,wns_ns,whs_ns,fmax_mhz,lut,ff,bram,dsp,place_directive,vivado,time" }
  puts $f "$AP_W,$mhz,$wns,$whs,$fmax,$lut,$ff,$br,$dsp,$AP_PLACE,[version -short],[clock format [clock seconds] -format {%Y-%m-%d %H:%M}]"
  close $f
  puts "AP: 宽度 $AP_W 目标 $mhz MHz  WNS $wns  WHS $whs  估计 Fmax $fmax MHz  LUT $lut  FF $ff  BRAM $br  DSP $dsp"
}
proc ap_bit {} {
  global AP_OUT
  if {[ap_wns] < 0 || [ap_wns min] < 0} { puts "AP: 警告：时序没有收敛（WNS [ap_wns] / WHS [ap_wns min]），这个码流不能用来出正式结果" }
  write_bitstream -force [file join $AP_OUT top.bit]
  puts "AP: 码流 [file join $AP_OUT top.bit]"
}
proc ap_program {{bit ""}} {
  global AP_OUT
  if {$bit eq ""} { set bit [file join $AP_OUT top.bit] }
  if {[catch {open_hw_manager}]} { catch {open_hw} }
  catch {connect_hw_server}
  catch {open_hw_target}
  set dev [lindex [get_hw_devices xc7z020*] 0]
  if {$dev eq ""} { error "没有找到 xc7z020：检查 USB 线（J8）、电源，跳线 JP1 放在 JTAG" }
  current_hw_device $dev
  set_property PROGRAM.FILE $bit $dev
  program_hw_devices $dev
  puts "AP: 下载完成。LED 应该开始跑马灯"
}
