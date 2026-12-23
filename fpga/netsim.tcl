# 网表功能仿真：让综合（或布线）以后的真实网表跑一遍自写 C 测试，串口输出和电脑上算的逐字节比。
# RTL 仿真和时序分析都查不出"综合把有用的逻辑删了"这类错（真的发生过，见 scripts/check_rtl.py 开头），换了 RTL 写法以后要跑一次。
#   ap_netsim            用当前打开的设计。46.8 万拍，半小时到一个半小时，看电脑忙不忙
#   ap_netsim 路径.dcp    先打开这个检查点
# 做法：程序直接写进块 RAM 的初值，复位以后先执行几条跳转代码（把串口改成每位 16 拍），再跑程序。
# 仿真没有延迟，时钟偏差没有意义，所以几级 BUFG 临时改成并联；时钟偏差对不对由时序分析负责。只改内存里的设计，不写回检查点。
proc ap_netsim {{dcp ""}} {
  global AP_ROOT
  if {$dcp ne ""} { catch { close_design }; open_checkpoint $dcp }
  set d [file join $AP_ROOT build vivado netsim]; file delete -force $d; file mkdir $d
  # 1. 程序写进块 RAM：bank b、字节 y、第 k 个 2 位 → g_bank[b].u/mem_reg_<y>_<k>，深度 16K
  set f [open [file join $AP_ROOT sw prebuilt ctest.bin] rb]; set img [read $f]; close $f
  binary scan $img iu* w; while {[llength $w] < 65536} { lappend w 0 }
  # lui t0,0x10000; li t1,15; sw t1,8(t0); lui t0,0x80000; jr t0 —— 放在复位地址
  set i [expr {0x3F000/4}]; foreach x {0x100002b7 0x00f00313 0x0062a423 0x800002b7 0x00028067} { lset w $i [expr {$x}]; incr i }
  for {set b 0} {$b < 4} {incr b} { for {set y 0} {$y < 4} {incr y} { for {set k 0} {$k < 4} {incr k} {
    set sh [expr {8*$y+2*$k}]; set p {}
    for {set n 0} {$n < 128} {incr n} {
      set hex ""                                ;# 128 个 2 位，低位在右；每 2 个拼一个十六进制数字
      for {set j 126} {$j >= 0} {incr j -2} {
        set a [expr {4*(128*$n+$j)+$b}]
        append hex [format %X [expr {(([lindex $w [expr {$a+4}]] >> $sh) & 3) << 2 | (([lindex $w $a] >> $sh) & 3)}]]
      }
      lappend p [format INIT_%02X $n] "256'h$hex"
    }
    set_property -dict $p [get_cells "u_soc/u_ram/g_bank\[$b\].u/mem_reg_${y}_$k"]
  } } }
  set_property SIM_COLLISION_CHECK NONE [get_cells -hier -filter {REF_NAME =~ RAMB*}]
  # 2. BUFG 并联
  if {[llength [get_cells -quiet u_bck_e3]]} { foreach {k c n l} [lrange $::SK_BUFG 4 end] { disconnect_net -objects [get_pins $c/I]; connect_net -hierarchical -net clk_u -objects [get_pins $c/I] } }
  foreach c [get_cells -filter {REF_NAME == BUFG && NAME =~ u_bck*}] { set n [get_nets -of_objects [get_pins $c/I]]; if {$n ne "clk_u"} { error "ap_netsim：$c 还接在 $n 上，没有并联" } }
  write_verilog -mode funcsim -force [file join $d net.v]
  close_design
  # 3. 编译、仿真
  set here [pwd]; cd $d
  set V $::env(XILINX_VIVADO); set x [expr {$::tcl_platform(platform) eq "windows" ? ".bat" : ""}]
  foreach c [list [list xvlog -nolog [file join $V data verilog src glbl.v] net.v] [list xvlog -nolog -sv [file join $AP_ROOT sim tb_net.sv]] \
                  [list xelab -nolog -L unisims_ver -L unimacro_ver -L secureip -timescale 1ps/1ps -O3 -mt 8 tb_net glbl -s net] [list xsim net -nolog -R]] {
    if {[catch { exec [file join $V bin [lindex $c 0]$x] {*}[lrange $c 1 end] >>& log.txt } e]} { cd $here; error "ap_netsim：[lindex $c 0] 失败，看 $d/log.txt" }
  }
  cd $here
  # 4. 比较
  set f [open [file join $d out.txt] rb]; set got [string map {"\r" ""} [read $f]]; close $f
  set f [open [file join $AP_ROOT sw ctest expected.txt] rb]; set exp [string map {"\r" ""} [read $f]]; close $f
  if {$got eq $exp} { puts "AP: 网表仿真通过：自写 C 测试的输出和电脑一致" } else { puts "AP: **网表仿真不通过**：看 $d/out.txt，应该是 sw/ctest/expected.txt" }
  return [expr {$got eq $exp}]
}
