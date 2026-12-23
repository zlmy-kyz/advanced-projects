# Vivado 流程，非工程模式。两种用法：
#   1) 命令行：  fpga\build.bat   或   vivado -mode batch -source fpga/build.tcl -tclargs w=3 div8=50
#   2) 交互 / vivado-mcp：在仓库根目录 source fpga/flow.tcl，然后一步一步调下面的过程
#        ap_synth 3 50            综合（发射宽度，CPU 频率 = 8000/div8 MHz）
#        ap_close                 布局布线，用时钟偏差收敛（skew.tcl，高频用这个，约 40 分钟）
#        ap_sweep {{Explore 0.1}} 或者：多试几种布局，挑最快的（skew.tcl）
#        ap_impl Explore          或者：普通的布局布线（低频用这个就够，约 10 分钟）
#        ap_fmax                  布完线以后，把频率调到这次布线能到的最高一档（不动布局布线）
#        ap_netsim                网表功能仿真（半小时到一个半小时）。RTL 写法改动以后跑一次，确认综合没有做错
#        ap_report                出报告，并在 results/vivado_summary.csv 加一行
#        ap_bit                   生成码流
#        ap_program               通过 JTAG 下载
# 所有输出在 build/vivado/w<宽度>_div<div8>/
# 中文 Windows 上 source 默认按 GBK 读，全角符号后面紧跟的 [ 会被吃掉，所以先按 UTF-8 重读自己
if {[encoding system] ne "utf-8" && ![info exists AP_UTF8]} { set AP_UTF8 1; source -encoding utf-8 [info script]; unset AP_UTF8; return }
set AP_ROOT [file normalize [file join [file dirname [info script]] ..]]
set AP_PART xc7z020clg400-1

proc ap_synth {{w 3} {div8 80} {baud 921600} {directive PerformanceOptimized}} {
  global AP_ROOT AP_PART AP_OUT AP_SYN AP_W AP_DIV8 AP_PLACE AP_SYNTH_EXTRA AP_BAUD AP_PER
  if {![info exists AP_SYNTH_EXTRA]} { set AP_SYNTH_EXTRA {} }
  set AP_W $w; set AP_DIV8 $div8; set AP_PLACE "-"; set AP_BAUD $baud; set AP_PER [expr {$div8/8.0}]
  set AP_OUT [file join $AP_ROOT build vivado w${w}_div${div8}]
  file mkdir $AP_OUT; set AP_SYN [file join $AP_OUT synth.dcp]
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
    -verilog_define ISSUE_W=$w -verilog_define TCM_INIT=1 -generic CLK_DIV8=$div8 -generic BAUD=$baud {*}$AP_SYNTH_EXTRA
  write_checkpoint -force $AP_SYN
  report_utilization -hierarchical -file [file join $AP_OUT util_synth_hier.rpt]
  report_timing_summary -max_paths 20 -file [file join $AP_OUT timing_synth.rpt]
  puts "AP: 综合完成，估计 WNS = [ap_wns] ns"
}
# 换频率，不用重新综合，也不动布局布线：f = 125 × mul8 / div8 MHz，VCO = 125 × mul8 / 8（要在 600～1200 MHz）。
# 要改的只有三处：MMCM 的倍频和分频、软件能读到的频率值、串口分频的复位值（后两个是 soc.sv 里带初值的寄存器）
proc ap_retarget {mul8 div8 {baud 921600}} {
  global AP_PER AP_BAUD
  set hz [expr {(125000000*wide($mul8) + $div8/2) / $div8}]; set AP_PER [expr {8.0*$div8/$mul8}]; set AP_BAUD $baud
  set_property -dict [list CLKFBOUT_MULT_F [format %.3f [expr {$mul8/8.0}]] CLKOUT0_DIVIDE_F [format %.3f [expr {$div8/8.0}]]] [get_cells u_mmcm]
  foreach {reg n v} [list k_hz 32 $hz k_div 16 [expr {($hz + $baud/2)/$baud - 1}]] {
    for {set i 0} {$i < $n} {incr i} { set_property INIT 1'b[expr {($v >> $i) & 1}] [get_cells "u_soc/${reg}_reg\[$i\]"] }
  }
  puts "AP: 换成 [format %.3f [expr {$hz/1e6}]] MHz（VCO [expr {15.625*$mul8}] MHz）：WNS [ap_wns] / WHS [ap_wns min]"
}
# 找这次布线能到的最高频率。倍频、分频都能按 1/8 调，频率大约每 0.3 MHz 一档；VCO 不同抖动也不同，所以从高往低逐个试，第一个过的就是
proc ap_fmax {{baud 921600}} {
  global AP_PER AP_OUT
  if {[ap_wns min] < 0} { error "保持时间没过（[ap_wns min]），降频救不了" }
  set lim [expr {1000.0/($AP_PER - [ap_wns] - 0.02)}]; set l {}
  for {set m 48} {$m <= 76} {incr m} { for {set d 32} {$d <= 160} {incr d} { set f [expr {125.0*$m/$d}]; if {$f <= $lim && $f > $lim*0.97} { lappend l [list [format %.4f $f] $m $d] } } }
  # 频率一样的，先试 VCO 高的（抖动小）
  foreach x [lsort -decreasing -real -index 0 [lsort -decreasing -integer -index 1 $l]] {
    ap_retarget [lindex $x 1] [lindex $x 2] $baud
    if {[ap_wns] >= 0} { write_checkpoint -force [file join $AP_OUT final.dcp]; puts "AP: 最高频率 [lindex $x 0] MHz（倍频 [lindex $x 1]/8，分频 [lindex $x 2]/8）"; return [lindex $x 0] }
  }
  error "没找到能过的频率"
}
# 接着以前的结果做（重开 Vivado 以后用）。sub：ap_sweep 的子目录，例如 ExtraPostPlacementOpt_0.125；dcp：打开哪一步，空 = 不打开
proc ap_open {w div8 {sub ""} {dcp ""}} {
  global AP_ROOT AP_OUT AP_SYN AP_W AP_DIV8 AP_PLACE AP_PER
  set AP_W $w; set AP_DIV8 $div8; set AP_PER [expr {$div8/8.0}]; set AP_PLACE "-"
  set AP_OUT [file join $AP_ROOT build vivado w${w}_div${div8}]; set AP_SYN [file join $AP_OUT synth.dcp]
  if {$sub ne ""} { set AP_OUT [file join $AP_OUT $sub]; set AP_PLACE $sub+skew }
  if {$dcp ne ""} { catch {close_project}; open_checkpoint [file join $AP_OUT $dcp.dcp] }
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
source -encoding utf-8 [file join $AP_ROOT fpga skew.tcl]          ;# ap_close
source -encoding utf-8 [file join $AP_ROOT fpga netsim.tcl]        ;# ap_netsim
proc ap_num {rpt pat} { if {[regexp -line "\\|\\s*$pat\\s*\\|\\s*(\[0-9.\]+)" $rpt -> n]} { return $n } ; return "?" }
proc ap_report {} {
  global AP_ROOT AP_OUT AP_W AP_PER AP_PLACE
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
  set per $AP_PER; set mhz [format %.2f [expr {1000.0 / $per}]]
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
  if {[catch { program_hw_devices $dev } e]} { error "下载失败：${e}。DONE 没拉高就再下一次；老是这样，换个 USB 口或者改用外接电源（CLAUDE.md 第 3 步）" }
  puts "AP: 下载完成。LED 应该开始跑马灯"
}
