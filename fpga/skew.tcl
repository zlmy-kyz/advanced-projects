# 有计划地用时钟偏差（useful skew）收敛时序。由 flow.tcl 里的 ap_close 调用。
#
# 原理：寄存器的时钟提前一点，从它出发的路径就多出这么多时间，到它的路径少这么多。块 RAM 输出要 2.45 ns，从它出发的路径最紧，
# 而送到它的路径（尤其是取指那一口）有余量，让它的时钟早 0.25～0.5 ns，两边就平了。只有自己转自己的环（比如 ALU 结果下一拍又用）帮不上。
#
# 做法：几个 BUFG 首尾相接，放在相邻的位置，级和级之间走专用连线，每级固定约 0.25 ns（Vivado 的 DRC 规则 PLCK-1 就是查这个的）：
#     MMCM → 早 3 级 → 早 2 级 → 早 1 级 → 主时钟 clk → 晚 1 级 → 晚 2 级 → 晚 3 级
# 然后给每组寄存器选一级。全部还是同一个时钟，没有任何例外约束，每条路径的建立、保持时间都照常检查。
# Vivado 布线后的 phys_opt 自己也会这么做（-clock_opt），只是它一次挪一个、布局的时候不知道。
#
# 分三步：1) 布局前按组排（clock_groups.txt）；2) 布局后每个 slice 单独排；3) 布线后按真实延迟再排，和物理优化交替做
#
# 级别的单位是一个 BUFG；负 = 提前，正 = 推后

# ---------------------------------------------------------------- 乘法器
# 综合会按时序把乘法器的输入寄存器挪到乘法器后面（AREG=0、MREG=1），E1 到 DSP 就多出 1.5 ns 的建立时间。
# 改回"输入寄存器 + 输出寄存器"：两拍以后出 A*B，功能完全一样（没有复位、使能一直是 1）
proc ap_dsp_in {} {
  foreach d [get_cells -hier -filter {REF_NAME == DSP48E1 && NAME =~ *u_mul/*}] {
    if {[get_property AREG $d] != 0 || [get_property BREG $d] != 0 || [get_property MREG $d] != 1 || [get_property PREG $d] != 1} { continue }
    set v [get_nets -of [get_pins $d/CEP]]; set g [get_nets -of [get_pins $d/CEA1]]
    if {[get_property TYPE $v] ne "POWER" || [get_property TYPE $g] ne "GROUND"} { error "ap_dsp_in：$d 的使能不是常数" }
    set_property -dict {AREG 1 BREG 1 ACASCREG 1 BCASCREG 1 MREG 0} $d
    set p [get_pins [list $d/CEA2 $d/CEB2]]; disconnect_net -objects $p; connect_net -hierarchical -net $v -objects $p
    set p [get_pins $d/CEM];                 disconnect_net -objects $p; connect_net -hierarchical -net $g -objects $p
  }
  # 不许工具再挪
  set_property DONT_TOUCH true [get_cells -hier -filter {REF_NAME == DSP48E1 && NAME =~ u_soc/u_core/*}]
}

# ---------------------------------------------------------------- 时钟级联
set SK_BUFG {-3 u_bck_e3 clk_e3 BUFGCTRL_X0Y28  -2 u_bck_e2 clk_e2 BUFGCTRL_X0Y29  -1 u_bck_e1 clk_e1 BUFGCTRL_X0Y30
              0 u_bck    clk    BUFGCTRL_X0Y31   1 u_bck_l1 clk_l1 BUFGCTRL_X0Y16   2 u_bck_l2 clk_l2 BUFGCTRL_X0Y17
              3 u_bck_l3 clk_l3 BUFGCTRL_X0Y18}   ;# Y16～Y31 是一个环
set SK_E 3; set SK_L 3                          ;# 最多提前、推后几级
set SK_LV {-3 -2 -1 1 2 3}
set SK_CLKPIN {REF_PIN_NAME == CLK || REF_PIN_NAME == CLKARDCLK || REF_PIN_NAME == CLKBWRCLK || REF_PIN_NAME == C}
proc sk_net {lvl} { foreach {k c n s} $::SK_BUFG { if {$k == $lvl} { return $n } } }
proc sk_move {lvl pins} { if {[llength $pins]} { disconnect_net -objects $pins; connect_net -hierarchical -net [sk_net $lvl] -objects $pins } }
# 接成级联，放到相邻位置。已经有的（布局前并联的那几个）改接
proc sk_chain {} {
  set prev clk_u
  foreach {k c n s} $::SK_BUFG {
    if {![llength [get_cells -quiet $c]]} { create_cell -reference BUFG $c; create_net $n; connect_net -net $n -objects [get_pins $c/O] } else { disconnect_net -objects [get_pins $c/I] }
  }
  foreach {k c n s} $::SK_BUFG { connect_net -hierarchical -net $prev -objects [get_pins $c/I]; set prev $n }
  catch { unplace_cell [get_cells u_bfb] }; foreach {k c n s} $::SK_BUFG { catch { unplace_cell [get_cells $c] } }
  place_cell u_bfb BUFGCTRL_X0Y20
  foreach {k c n s} $::SK_BUFG { place_cell $c $s }
}
# 没布线时 Vivado 把 BUFG 之间的线估成约 2 ns，所以每次改完时钟先只布时钟网，时序才准
proc sk_route_clk {} { set l clk_u; foreach {k c n s} $::SK_BUFG { lappend l $n }; route_design -nets [get_nets $l] }

# ---------------------------------------------------------------- 第 1 步：布局前按组
# 时钟脚 / 数据脚 → 组名：触发器去掉下标和工具复制时加的后缀（_rep、_replica …，漏了它们，复制出来的就留在主时钟上）；数据 RAM 按"每个字节里的第几个 2 位"分（最高的带符号位，最紧）。
# 块 RAM 的两个口算同一组、同一个节点，永远用同一级时钟：这样同拍读写同一地址时，行为和单时钟完全一样
proc sk_group {pin} {
  set i [string last / $pin]
  set n [string map {u_soc/u_core/ {} u_soc/ {}} [string range $pin 0 $i-1]]
  regsub -all {_(rep|repN|replica|lopt|bret|psbram)(_*\d*)+$} $n {} n
  if {[regexp {^u_ram/.*mem_reg_\d_(\d)} $n -> k]} { return "RAM$k" }
  regsub -all {\[\d+\]} $n {} n; return $n
}
# 布局时各级的 BUFG 先并联（都直接接 MMCM）：布局器知道不同级的触发器不能放进同一个 slice；级差用等效的路径预算表示。
# 0.08：并联时跨级路径的公共部分短，时序分析会多算这么多悲观量
proc sk_groups_on {map T} {
  set fh [open $map r]; fconfigure $fh -encoding utf-8; array set lv {}
  foreach l [split [read $fh] "\n"] { if {[string index $l 0] ne "#" && [llength $l] == 2} { set lv([lindex $l 0]) [lindex $l 1] } }
  close $fh
  foreach k $::SK_LV { set L($k) {}; set C($k) {} }
  foreach c [get_cells -hier -filter {NAME =~ u_soc/* && (REF_NAME =~ FD* || REF_NAME =~ DSP48* || REF_NAME =~ RAMB*)}] {
    set ram [string match RAMB* [get_property REF_NAME $c]]
    foreach p [get_pins -quiet -of_objects $c -filter $::SK_CLKPIN] {
      set g [sk_group $p]; if {![info exists lv($g)]} { continue }
      set k $lv($g); lappend L($k) $p
      if {!$ram} { lappend C($k) $c } else {
        # 只要真正有建立时间的引脚；把 CASCADEIN、INJECT 这些也写进去，Vivado 会报一堆 critical warning
        foreach q [get_pins -quiet -of_objects $c -filter {DIRECTION == IN && IS_CONNECTED == 1}] { if {[regexp {/(ADDR|DI|WE|EN|RSTRAM)[^/]*$} $q]} { lappend C($k) $q } }
      }
    }
  }
  foreach {k c n s} $::SK_BUFG {
    if {$k == 0 || ![info exists L($k)] || ![llength $L($k)]} { continue }
    create_cell -reference BUFG $c; create_net $n; connect_net -net clk_u -objects [get_pins $c/I]; connect_net -net $n -objects [get_pins $c/O]
    sk_move $k $L($k)
    set_max_delay [expr {$T-0.25*$k+0.08}] -from $L($k); set_max_delay [expr {$T+0.25*$k+0.08}] -to $C($k)
    puts "AP: 时钟级别 $k：[llength $L($k)] 个时钟脚"
  }
  foreach v $::SK_LV { foreach w $::SK_LV {
    if {[llength $L($v)] && [llength $L($w)]} { set_max_delay [expr {$T+0.25*($w-$v)+($v == $w ? 0 : 0.08)}] -from $L($v) -to $C($w) }
  } }
}
# 布完局：全部时序约束清掉，重新读正式的约束文件（一条例外都不会留下），BUFG 改成级联
proc sk_groups_off {} { reset_timing; read_xdc [file join $::AP_ROOT fpga pynq_z2.xdc]; sk_chain }

# 改了 RTL 结构以后重算 clock_groups.txt：先用旧表布一次局，再导出每对组之间的最差余量，最后求解。
#   ap_open 3 50 "" place;  ap_group_pairs build/vivado/pairs.txt
#   python scripts/clock_groups.py build/vivado/pairs.txt fpga/clock_groups.txt        （在命令行里跑，Vivado 里调 python 会卡住）
# 余量按每条路径两头现在的级别换算成"同一级"，同一时钟区和跨时钟区分开记。
# 行：G 组 时钟脚数 类型 ； Q 起点组 终点组 同区(1/0) 换算后余量 条数
proc ap_group_pairs {file {lim 0.75}} {
  foreach {k c n s} $::SK_BUFG { foreach p [get_pins -quiet -leaf -of_objects [get_nets -quiet -segments $n] -filter {DIRECTION == IN}] { set lp($p) $k } }
  foreach c [get_cells -hier -filter {REF_NAME =~ FD* || REF_NAME =~ DSP48* || REF_NAME =~ RAMB* || REF_NAME =~ RAMD* || REF_NAME =~ RAMS* || REF_NAME =~ SRL*}] {
    set r [get_property REF_NAME $c]; set rg($c) [sk_region [get_property LOC $c]]
    foreach p [get_pins -quiet -of_objects $c -filter $::SK_CLKPIN] {
      set g [sk_group $p]; lappend gp($g) $p; set gt($g) $r; set lv($c) [expr {[info exists lp($p)] ? $lp($p) : 0}]
    }
  }
  set f [open $file w]
  foreach g [lsort [array names gp]] { puts $f "G $g [llength $gp($g)] $gt($g)" }
  foreach g [lsort [array names gp]] {
    set ts [get_timing_paths -quiet -from $gp($g) -max_paths 1500 -nworst 1 -slack_lesser_than $lim]
    if {![llength $ts]} { continue }
    array unset w; array unset m
    foreach a [get_property STARTPOINT_PIN $ts] e [get_property ENDPOINT_PIN $ts] s [get_property SLACK $ts] {
      set ca [string range $a 0 [string last / $a]-1]; set ce [string range $e 0 [string last / $e]-1]
      if {![info exists lv($ca)] || ![info exists lv($ce)]} { continue }
      set d [expr {$lv($ce)-$lv($ca)}]; set q [expr {$rg($ca) == $rg($ce)}]; set x "[sk_group $e] $q"; set y [expr {$s-[sk_F $d $q]}]
      if {![info exists w($x)] || $y < $w($x)} { set w($x) $y }; incr m($x)
    }
    foreach x [lsort [array names w]] { puts $f "Q $g $x [format %.3f $w($x)] $m($x)" }
  }
  close $f; puts "AP: 导出 [array size gp] 组"
}

# ---------------------------------------------------------------- 第 2、3 步：每个 slice、RAM 端口、DSP 单独排
# 节点 = 位置。一个 slice 只有一个时钟，里面有分布式 RAM、移位寄存器的不动
proc sk_node {pin} {
  set c [get_cells -quiet -of_objects [get_pins -quiet $pin]]; return [expr {$c eq "" ? "?" : [get_property LOC $c]}]
}
# 量：每对节点之间最差的建立、保持余量，写进文件。
# 余量多大以内的都要量：求解器看不到的路径会当成没有约束。两头最多差 6 级，建立余量最多变 1.6 ns，所以要量到 1.65；
# 保持余量变化小，差一点布线时能补，量到 hlim 就行（只量到 0.95 的时候，真的出过一个 slice 从 +3 级挪到 −3 级、一下差 0.4 ns 的事）
proc sk_measure {file {hlim 0.6} {lim 1.65}} {
  global sk_pins; array unset sk_pins; array unset lvl; array unset fix; array unset ep
  foreach {k c n s} $::SK_BUFG { foreach p [get_pins -quiet -leaf -of_objects [get_nets -quiet -segments $n] -filter {DIRECTION == IN}] { set lp($p) $k } }
  foreach c [get_cells -hier -filter {REF_NAME =~ FD* || REF_NAME =~ DSP48* || REF_NAME =~ RAMB* || REF_NAME =~ RAMD* || REF_NAME =~ RAMS* || REF_NAME =~ SRL*}] {
    set r [get_property REF_NAME $c]
    foreach p [get_pins -quiet -of_objects $c -filter $::SK_CLKPIN] {
      set n [get_property LOC $c]
      lappend sk_pins($n) $p; set lvl($n) [expr {[info exists lp($p)] ? $lp($p) : 0}]
      if {[regexp {^(RAMD|RAMS|SRL)} $r]} { set fix($n) 1 }
    }
  }
  set f [open $file w]
  foreach n [array names sk_pins] { puts $f "N $n $lvl($n) [llength $sk_pins($n)] [info exists fix($n)] [lindex $sk_pins($n) 0]" }
  foreach {kind lm opt} [list S $lim {} H $hlim -hold] { foreach n [array names sk_pins] {
    set ts [get_timing_paths -quiet {*}$opt -from $sk_pins($n) -max_paths 1000 -nworst 1 -slack_lesser_than $lm]
    if {![llength $ts]} { continue }
    array unset w
    foreach e [get_property ENDPOINT_PIN $ts] s [get_property SLACK $ts] {
      if {![info exists ep($e)]} { set ep($e) [sk_node $e] }
      set m $ep($e); if {![info exists w($m)] || $s < $w($m)} { set w($m) $s }
    }
    foreach m [array names w] { puts $f "$kind $n $m $w($m)" }
  } }
  close $f
}
# ---- 级差的真实影响，从布线后的设计标定（改了级别的 1600 条保持路径，预测误差 80% 在 ±0.02 ns 以内）----
# d = 终点级别 - 起点级别。建立：每晚一级多 0.226，每早一级少 0.247；只要不同级就再少一截（时钟树干不再共用，时序分析多扣的悲观量）：
# 同一时钟区 0.14，不同时钟区 0.02。保持：每晚一级只少 0.062（最坏在快角），不同级、同一时钟区再少 0.235
proc sk_F {d same} { return [expr {($d > 0 ? 0.226*$d : 0.247*$d) - ($d == 0 ? 0 : $same ? 0.14 : 0.02)}] }
proc sk_G {d same} { return [expr {-0.062*$d - ($d != 0 && $same ? 0.235 : 0)}] }
proc sk_region {n} {
  if {[regexp {^SLICE_X(\d+)Y(\d+)} $n -> x y]} { return [expr {($x >= 50)*8 + $y/50}] }
  if {[regexp {^RAMB36_X(\d+)Y(\d+)} $n -> x y]} { return [expr {($x >= 3)*8 + $y/10}] }
  if {[regexp {^(?:RAMB18|DSP48)_X(\d+)Y(\d+)} $n -> x y]} { return [expr {($x >= 3)*8 + $y/20}] }
  return -1
}
# 读测量结果。A(i)：建立边 {对方 换算到同级时的余量 方向 同区}，B(i)：保持边；方向 1 = 自己是终点，-1 = 自己是起点
proc sk_load {file} {
  upvar nm nm l0 l0 cnt cnt fx fx A A B B self self n n
  set fh [open $file r]; set txt [read $fh]; close $fh
  array set id {}; set nm {-}; set l0 {0}; set cnt {0}; set fx {0}; set rg {-1}; set self 9.0
  set A(0) {}; set B(0) {}
  foreach line [split $txt "\n"] { switch [string index $line 0] {
    N { lassign $line - a l c f; set i [llength $nm]; set id($a) $i; lappend nm $a; lappend l0 $l; lappend cnt $c; lappend fx $f; lappend rg [sk_region $a]; set A($i) {}; set B($i) {} }
    S - H { lassign $line k u v s; if {![info exists id($u)] || ![info exists id($v)]} { continue }
      if {$u eq $v} { if {$k eq "S" && $s < $self} { set self $s }; continue }
      set u $id($u); set v $id($v); set same [expr {[lindex $rg $u] == [lindex $rg $v]}]; set d [expr {[lindex $l0 $v]-[lindex $l0 $u]}]
      if {$k eq "S"} { set s [expr {$s-[sk_F $d $same]}]; lappend A($u) $v $s -1 $same; lappend A($v) $u $s 1 $same
      } else { set s [expr {$s-[sk_G $d $same]}]; lappend B($u) $v $s -1 $same; lappend B($v) $u $s 1 $same } }
  } }
  set n [llength $nm]
}
proc sk_tables {} { uplevel { for {set d -8} {$d <= 8} {incr d} { foreach q {0 1} { set F($d,$q) [sk_F $d $q]; set G($d,$q) [sk_G $d $q] } } } }
proc sk_stat {} { uplevel {
  set w $self; set t 0; set k 0; set h 9; set hk 0
  for {set i 1} {$i < $n} {incr i} {
    foreach {m s g q} $A($i) { if {$g < 0} { continue }; set y [expr {$s+$F([expr {$x($i)-$x($m)}],$q)}]; if {$y < $w} { set w $y }; if {$y < 0} { set t [expr {$t+$y}]; incr k } }
    foreach {m s g q} $B($i) { if {$g < 0} { continue }; set y [expr {$s+$G([expr {$x($i)-$x($m)}],$q)}]; if {$y < $h} { set h $y }; if {$y < 0} { incr hk } }
  }
  set res [format "最差 %.3f 合计 %.1f（%d 对），保持 %.3f（%d 对负）" $w $t $k $h $hk]
} }
proc sk_save {ofile} { uplevel [list set ofile_ $ofile]; uplevel {
  set f_ [open $ofile_ w]; set moved 0
  for {set i 1} {$i < $n} {incr i} { if {$x($i) != [lindex $l0 $i]} { puts $f_ "[lindex $nm $i] $x($i)"; incr moved } }
  close $f_
} }
# 方法一：总代价最小。代价 = 每条建立路径 exp(-(余量-TGT)/T) + 保持余量不够的惩罚 + 改动代价；逐个节点试每个级别
proc sk_solve_cost {file ofile E L {TGT 0.05} {T 0.035} {HW 3.0} {PEN 3e-4}} {
  set t0 [clock milliseconds]; sk_load $file; sk_tables
  for {set i 0} {$i < $n} {incr i} { set x($i) [lindex $l0 $i] }
  sk_stat; set r0 $res
  for {set it 1} {$it <= 40} {incr it} {
    set ch 0
    for {set i 1} {$i < $n} {incr i} {
      if {[lindex $fx $i] || (![llength $A($i)] && ![llength $B($i)])} { continue }
      set bc 1e99; set bx $x($i); set o [lindex $l0 $i]; set pn [expr {$PEN*[lindex $cnt $i]}]
      for {set k [expr {-$E}]} {$k <= $L} {incr k} {
        set c [expr {$k != $o ? $pn : 0.0}]
        foreach {m s g q} $A($i) { set y [expr {$s+$F([expr {$g*($k-$x($m))}],$q)}]; if {$y < 0.4} { set c [expr {$c+exp(($TGT-$y)/$T)}] } }
        foreach {m s g q} $B($i) { set y [expr {$s+$G([expr {$g*($k-$x($m))}],$q)}]; if {$y < 0.02} { set c [expr {$c+$HW*(0.02-$y)}] } }
        if {$k == $x($i)} { set c [expr {$c-1e-9}] }
        if {$c < $bc} { set bc $c; set bx $k }
      }
      if {$bx != $x($i)} { set x($i) $bx; incr ch }
    }
    if {!$ch} { break }
  }
  sk_stat; sk_save $ofile
  return "排时钟：原来 $r0；排完 $res；动了 $moved 个节点，$it 轮 [expr {([clock milliseconds]-$t0)/1000}] 秒"
}
# 保持余量的下限：够 HMIN 就行；原来就不到 HMIN 的，不许更差；原来是负的，一定要改到 0.005 以上
proc sk_hlim {h HMIN} { return [expr {($h >= $HMIN ? $HMIN : $h < 0.005 ? 0.005 : $h)-1e-6}] }
# 方法二：最差余量最大（精确）。级别是整数，建立时间要求"终点至少比起点晚几级"，保持时间要求"最多晚几级"，都是差分约束，最短路松弛就能判断做不做得到；
# 二分找最大的余量。"终点比起点早"时保持时间也可能变差（同一时钟区不再共用树干），这种不是单调的：发现了就补一条"不许更早"再解。
# 然后在不低于它的前提下少动、少留紧路径
proc sk_solve_exact {file ofile E L {GOAL 0.05} {HMIN 0.04}} {
  set t0 [clock milliseconds]; sk_load $file; sk_tables
  for {set i 0} {$i < $n} {incr i} { set x($i) [lindex $l0 $i]; set fix($i) {} }
  sk_stat; set r0 $res
  # 保持：最多晚几级（原来就不满足的，允许维持原样）
  for {set i 1} {$i < $n} {incr i} { foreach {m s g q} $B($i) { if {$g < 0} { continue }           ;# m -> i
    set d0 [expr {$x($i)-$x($m)}]; set lim [sk_hlim [expr {$s+$G($d0,$q)}] $HMIN]; set dm $d0
    for {set d 6} {$d >= -6} {incr d -1} { if {$s+$G($d,$q) >= $lim} { set dm $d; break } }
    lappend fix($m) $i $dm                                                                           ;# x_i <= x_m + dm
  } }
  for {set i 1} {$i < $n} {incr i} { if {[lindex $fx $i]} { lappend fix(0) $i 0; lappend fix($i) 0 0 } else { lappend fix(0) $i $L; lappend fix($i) 0 $E } }
  set low [expr {-($E+$L)-3}]
  set try {{lam start} { upvar A A F F fix fix n n low low        ;# 做得到就返回各节点的级别
    for {set d -6} {$d <= 6} {incr d} { foreach q {0 1} { set f($d,$q) $F($d,$q) } }
    for {set i 0} {$i < $n} {incr i} { set x($i) [lindex $start $i]; set q_($i) 1; lappend Q $i }
    while {[llength $Q]} {
      set R {}
      foreach a $Q {
        set q_($a) 0; set xa $x($a)
        foreach {m s g q} $A($a) { if {$g < 0} { continue }           ;# m -> a：x_a - x_m >= dmin，也就是 x_m <= x_a - dmin
          set z [expr {$lam-$s}]; set d [expr {$z <= $f(-6,$q) ? -6 : $z <= $f(-5,$q) ? -5 : $z <= $f(-4,$q) ? -4 : $z <= $f(-3,$q) ? -3 : $z <= $f(-2,$q) ? -2 : $z <= $f(-1,$q) ? -1 : $z <= 0 ? 0 : $z <= $f(1,$q) ? 1 : $z <= $f(2,$q) ? 2 : $z <= $f(3,$q) ? 3 : $z <= $f(4,$q) ? 4 : $z <= $f(5,$q) ? 5 : $z <= $f(6,$q) ? 6 : 99}]
          set y [expr {$xa-$d}]; if {$y < $x($m)} { set x($m) $y; if {!$q_($m)} { set q_($m) 1; lappend R $m } }
        }
        foreach {b w} $fix($a) { set y [expr {$xa+$w}]; if {$y < $x($b)} { set x($b) $y; if {!$q_($b)} { set q_($b) 1; lappend R $b } } }
      }
      if {$x(0) < $low} { return {} }
      set Q $R
    }
    set r {}; for {set i 0} {$i < $n} {incr i} { lappend r [expr {$x($i)-$x(0)}] }; return $r
  }}
  set best {}; set lo -0.9; set nadd 0
  for {set round 0} {$round < 12} {incr round} {
    set hi [expr {min($self, $round ? $lo+0.0001 : 0.4)}]; set lo -0.9; set best {}
    set r [apply $try $hi $l0]; if {[llength $r]} { set lo $hi; set best $r } else {
      while {$hi-$lo > 0.003} { set m_ [expr {($lo+$hi)/2}]; set r [apply $try $m_ [expr {[llength $best] ? $best : $l0}]]; if {[llength $r]} { set lo $m_; set best $r } else { set hi $m_ } }
    }
    if {![llength $best]} { return "精确排时钟：无解" }
    for {set i 0} {$i < $n} {incr i} { set x($i) [lindex $best $i] }
    # "更早"也违反保持时间的边：补一条不许更早
    set add 0
    for {set i 1} {$i < $n} {incr i} { foreach {m s g q} $B($i) { if {$g < 0} { continue }
      set d [expr {$x($i)-$x($m)}]; set d0 [expr {[lindex $l0 $i]-[lindex $l0 $m]}]
      set h0 [expr {$s+$G($d0,$q)}]
      if {$d < 0 && $s+$G($d,$q) < [sk_hlim $h0 $HMIN] && ($d != $d0 || $h0 < 0)} { lappend fix($i) $m [expr {$d0 < 0 && $h0 >= 0 ? -$d0 : 0}]; incr add }
    } }
    incr nadd $add; if {!$add} { break }
  }
  # 收尾：不低于 lo，保持不变差，少动、少留紧路径
  for {set it 0} {$it < 30} {incr it} {
    set ch 0
    for {set i 1} {$i < $n} {incr i} {
      if {[lindex $fx $i]} { continue }
      set bc 1e99; set bx $x($i); set o [lindex $l0 $i]
      for {set k [expr {-$E}]} {$k <= $L} {incr k} {
        set c [expr {$k != $o ? 0.02 : 0.0}]; set ok 1
        foreach {m s g q} $A($i) { set y [expr {$s+$F([expr {$g*($k-$x($m))}],$q)}]; if {$y < $lo-1e-6} { set ok 0; break }; if {$y < $GOAL} { set c [expr {$c+1+($GOAL-$y)*20}] } }
        if {$ok} { foreach {m s g q} $B($i) { set y [expr {$s+$G([expr {$g*($k-$x($m))}],$q)}]; if {$y < $HMIN} { set c [expr {$c+20+($HMIN-$y)*200}] } } }
        if {!$ok} { continue }
        if {$k == $x($i)} { set c [expr {$c-1e-6}] }
        if {$c < $bc} { set bc $c; set bx $k }
      }
      if {$bx != $x($i)} { set x($i) $bx; incr ch }
    }
    if {!$ch} { break }
  }
  sk_stat; sk_save $ofile
  return [format "精确排时钟：原来 %s；理论最好 %.3f，得到 %s；动了 %d 个节点（补了 %d 条保持约束，%.0f 秒）" $r0 $lo $res $moved $nadd [expr {([clock milliseconds]-$t0)/1000.0}]]
}
# 按结果改接时钟脚
proc sk_apply {file} {
  global sk_pins
  set fh [open $file r]; array set mv {}; set n 0
  foreach l [split [read $fh] "\n"] { if {[llength $l] == 2} { set k [lindex $l 1]; if {![info exists mv($k)]} { set mv($k) {} }; set mv($k) [concat $mv($k) $sk_pins([lindex $l 0])]; incr n } }
  close $fh
  foreach k [array names mv] { sk_move $k $mv($k) }
  sk_route_clk
  return $n
}

# ---------------------------------------------------------------- 整条流程
proc sk_tns {} { set l [get_timing_paths -quiet -max_paths 5000 -nworst 1 -slack_lesser_than 0]; set s 0.0; if {[llength $l]} { foreach x [get_property SLACK $l] { set s [expr {$s+$x}] } }; return $s }
proc sk_st {} { return [format "WNS %.3f / TNS %.2f / WHS %.3f" [ap_wns] [sk_tns] [ap_wns min]] }
proc sk_bad_routes {} { return [llength [get_nets -quiet -hier -filter {ROUTE_STATUS == UNROUTED || ROUTE_STATUS == PARTIAL || ROUTE_STATUS == CONFLICTS}]] }
proc sk_note {m} { set f [open [file join $::AP_OUT close.log] a]; fconfigure $f -encoding utf-8; puts $f $m; close $f; puts "AP: $m" }
# 布线后的物理优化：不带 -clock_opt，时钟只由上面的求解来排（工具自己会单独挪 RAM 的一个口）
proc sk_phys_routed {} { catch { phys_opt_design -placement_opt -routing_opt -rewire -critical_cell_opt -critical_pin_opt } }
proc sk_phys {margin} { if {$margin} { set_clock_uncertainty -setup $margin [get_clocks clk_u] }; catch { phys_opt_design -directive AggressiveExplore }; if {$margin} { set_clock_uncertainty -setup 0 [get_clocks clk_u] } }

# 留到目前为止最好的一次。保持时间必须过；建立时间不够 0 也留着，之后 ap_fmax 按实际余量定频率
proc sk_keep {} {
  if {[ap_wns min] < 0 || [sk_bad_routes] || [ap_wns] <= $::sk_best+1e-4} { return }
  set ::sk_best [ap_wns]; write_checkpoint -force [file join $::AP_OUT route.dcp]
}
# 量一次，让最差的一条尽量好，改时钟
proc sk_exact {name} {
  set f [file join $::AP_OUT $name]; sk_measure $f.txt 0.7; set m [sk_solve_exact $f.txt $f.map $::SK_E $::SK_L]; sk_note "  $m"
  set v -99; regexp {得到 最差 ([-0-9.]+)} $m -> v; return $v
}

# 从 synth.dcp 开始布局布线，把最差的建立余量尽量往上推。目标周期可以比做得到的更紧，跑完用 ap_fmax 按实际余量定频率。
#   place   布局策略。Explore、ExtraPostPlacementOpt 比较好；ExtraTimingOpt 会让 Vivado 2019.2 崩溃
#   over    布局时多压的裕量（ns），布线前去掉。目标周期减去它，大约比做得到的紧 0.2 ns 最好，压过头反而更差
#   groups  布局前按组排时钟的表
#   giveup  布线后第一次排完时钟，预计的周期比这个（ns）还长就放弃，扫布局用
# 分两步，各自从检查点开始，可以单独重做：接着上一步直接跑和重新打开检查点跑，结果会不一样
proc ap_close {{place Explore} {over 0.125} {groups clock_groups.txt} {giveup 99}} {
  set ::AP_PLACE ${place}_$over+skew
  sk_place $place $over $groups; return [sk_route $giveup]
}

# 布局：synth.dcp → place.dcp
proc sk_place {place over groups} {
  global AP_ROOT AP_OUT AP_SYN AP_DIV8
  set T [expr {$AP_DIV8/8.0}]; set t0 [clock seconds]
  set_param general.maxThreads 8
  catch { close_project }; open_checkpoint $AP_SYN
  ap_dsp_in
  opt_design -directive Explore
  # Sobel 放右上角，给核让出中间
  create_pblock pb_nice; add_cells_to_pblock pb_nice [get_cells u_soc/u_nice]
  resize_pblock pb_nice -add {SLICE_X62Y100:SLICE_X113Y149 DSP48_X3Y40:DSP48_X4Y59}
  # 1. 布局前按组
  sk_groups_on [file join $AP_ROOT fpga $groups] $T
  if {$over > 0} { set_clock_uncertainty -setup $over [get_clocks clk_u] }
  place_design -directive $place
  phys_opt_design -directive AggressiveExplore
  if {[ap_wns] < 0} { phys_opt_design -directive AggressiveFanoutOpt; phys_opt_design -directive AggressiveExplore }
  if {$over > 0} { set_clock_uncertainty -setup 0 [get_clocks clk_u] }
  sk_groups_off; sk_route_clk
  sk_note "布局 $place 裕量 $over 时钟表 [file tail $groups] 目标 $T ns：[sk_st]（[expr {[clock seconds]-$t0}] 秒）"
  # 2. 布局后逐个 slice
  foreach k {1 2} {
    set f [file join $AP_OUT skew_p$k]; sk_measure $f.txt 0.5
    sk_note "  [sk_solve_cost $f.txt $f.map $::SK_E $::SK_L 0.05 0.035 10.0]"; sk_apply $f.map; set a [sk_st]
    sk_phys 0.15; sk_route_clk
    sk_note "  布线前第 $k 轮：$a → [sk_st]（[expr {[clock seconds]-$t0}] 秒）"
  }
  write_checkpoint -force [file join $AP_OUT place.dcp]
}
# 试一种布线策略：place.dcp → try_<策略>.dcp。返回排完时钟以后预计的最差余量
# 差别很大：同一个布局（6.375 ns），排完时钟以后默认策略 -0.272，AdvancedSkewModeling -0.192，HigherDelayCost -0.109，NoTimingRelaxation +0.016。
# 布线器觉得时序难做到就会自己"放宽时序"，NoTimingRelaxation 不许它放宽，慢一倍但是值得。别的策略也可能碰巧更好，所以依次试，够了就停
set SK_ROUTES {NoTimingRelaxation AggressiveExplore HigherDelayCost AdvancedSkewModeling}
proc sk_try {directive} {
  global AP_OUT; set t0 [clock seconds]
  set_param general.maxThreads 8
  catch { close_project }; open_checkpoint [file join $AP_OUT place.dcp]
  route_design -directive $directive; set a [sk_st]
  if {[ap_wns] < 0.03} { sk_phys_routed }
  set f [file join $AP_OUT try_$directive]; write_checkpoint -force $f.dcp
  sk_measure $f.txt 0.7; set m [sk_solve_exact $f.txt $f.map $::SK_E $::SK_L]; set v -99; regexp {得到 最差 ([-0-9.]+)} $m -> v
  sk_note "布线 $directive：$a → [sk_st]，排完时钟预计 $v（[expr {[clock seconds]-$t0}] 秒）"
  set fh [open [file join $AP_OUT tries.txt] a]; puts $fh "$v $directive"; close $fh
  return $v
}
# 布线后按真实延迟交替做"排时钟"和"物理优化"，直到建立、保持都过，或者连续两轮没有进展。到目前为止最好的一次存在 route.dcp
proc sk_refine {directive rounds} {
  global AP_OUT; set t0 [clock seconds]; set v0 -99; set stall 0
  catch { close_project }; open_checkpoint [file join $AP_OUT try_$directive.dcp]; set_param general.maxThreads 8; sk_keep
  for {set k 1} {$k <= $rounds && $::sk_best < 0} {incr k} {
    # 甲：最差的一条尽量好。保持时间差一点就再量再排一次，不补布线（补布线会把建立弄差）
    set v [sk_exact skew_r$k]; set f [file join $AP_OUT skew_r$k]
    if {$v > $::sk_best+0.002} {
      sk_apply $f.map; sk_keep; sk_note "  第 $k 轮甲：[sk_st]（[expr {[clock seconds]-$t0}] 秒）"
      if {[ap_wns min] < 0 && [ap_wns min] > -0.1} { sk_exact skew_h$k; sk_apply [file join $AP_OUT skew_h$k].map; sk_keep; sk_note "    再排一次保持：[sk_st]" }
      if {$::sk_best >= 0} { break }
      sk_measure $f.txt 0.7
    }
    # 乙：把不够的集中到少数几条，留给物理优化
    sk_note "  [sk_solve_cost $f.txt $f.map $::SK_E $::SK_L 0.03 0.02 60.0 1e-3]"; sk_apply $f.map; set a [sk_st]
    if {[sk_bad_routes] || [ap_wns min] < -0.1} { route_design -directive $directive; append a " → 补布线 [sk_st]" }
    sk_phys_routed; sk_keep
    sk_note "  第 $k 轮乙：$a → [sk_st]（[expr {[clock seconds]-$t0}] 秒）"
    set stall [expr {$v < $v0+0.004 ? $stall+1 : 0}]; if {$v > $v0} { set v0 $v }; if {$stall >= 2} { break }
  }
  foreach k {1 2 3} { if {$::sk_best >= 0} { break }
    sk_exact skew_z$k; sk_apply [file join $AP_OUT skew_z$k].map; set b $::sk_best; sk_keep; sk_note "  收尾第 $k 次：[sk_st]"
    if {[ap_wns min] >= 0 && $::sk_best <= $b+0.002} { break }
  }
}
# 布线、收敛：place.dcp → route.dcp。返回实际做到的周期（ns）。
# 逐种布线策略：布一次，离目标不远就接着优化，到 0 就停；不行再换下一种（试过的布线结果留着，重跑时不重做）
proc sk_route {{giveup 99} {routes ""} {rounds 6}} {
  global AP_OUT AP_DIV8 AP_PER
  set T [expr {$AP_DIV8/8.0}]; set AP_PER $T; set t0 [clock seconds]; set ::sk_best -99
  if {$routes eq ""} { set routes $::SK_ROUTES }
  array set tried {}
  if {[file exists [file join $AP_OUT tries.txt]]} { set fh [open [file join $AP_OUT tries.txt] r]; foreach l [split [read $fh] "\n"] { if {[llength $l] == 2} { set tried([lindex $l 1]) [lindex $l 0] } }; close $fh }
  foreach d $routes {
    set v [expr {[info exists tried($d)] ? $tried($d) : [sk_try $d]}]
    if {$T-$v > $giveup || $v < $::sk_best-0.05} { sk_note "$d 预计只有 [format %.3f [expr {$T-$v}]] ns，不接着优化"; continue }
    sk_refine $d $rounds; if {$::sk_best >= 0} { break }
  }
  if {$::sk_best < -50} { sk_note "== 没有做出能用的结果（[expr {[clock seconds]-$t0}] 秒）"; return 99 }
  # 换回最好的一次
  close_project; open_checkpoint [file join $AP_OUT route.dcp]
  report_exceptions -file [file join $AP_OUT exceptions.rpt]
  set r [format %.3f [expr {$T-[ap_wns]}]]
  sk_note "== [sk_st]，实际 $r ns = [format %.1f [expr {1000.0/$r}]] MHz（[expr {[clock seconds]-$t0}] 秒）"
  return $r
}
# 布局有随机性：同一个设计，策略或裕量稍微一变，结果能差 0.2 ns。所以多试几种，留最快的。
#   l：{布局策略 裕量 时钟表（可省）} 的列表。每种一个子目录；总表在 build/vivado/w<宽度>_div<div8>/sweep.txt（几个 Vivado 可以同时各扫一部分）
proc ap_sweep {l} {
  global AP_OUT
  set top $AP_OUT; set sum [file join $top sweep.txt]
  foreach x $l {
    lassign $x place over groups; set d ${place}_$over; if {$groups eq ""} { set groups clock_groups.txt } else { append d _[file rootname [file tail $groups]] }
    set AP_OUT [file join $top $d]; file mkdir $AP_OUT
    if {[catch {
      if {![file exists [file join $AP_OUT place.dcp]]} { sk_place $place $over $groups }
      set best 99; if {[file exists $sum]} { set f [open $sum r]; foreach y [split [read $f] "\n"] { if {[llength $y] == 2 && [lindex $y 0] < $best} { set best [lindex $y 0] } }; close $f }
      sk_route [expr {$best+0.07}]
    } r]} { sk_note "== 出错：$r"; set r 99 }
    set f [open $sum a]; puts $f "$r $d"; close $f
    if {$r <= $::AP_DIV8/8.0} { break }                ;# 已经做到目标了
  }
  set AP_OUT $top; puts "AP: 扫完了，看 $sum；用 ap_open 打开最快的那次"
}
