# 综合：yosys -c syn/synth.tcl。环境变量 OUT = 输出目录，TNS_PS = 给 ABC 的目标周期，ABCS = 自己的 ABC 脚本（可选）
yosys -import
set top [expr {[info exists ::env(TOP)] ? $::env(TOP) : "chip"}]
set out $::env(OUT); file mkdir $out out/lib
set P /foss/pdks/ihp-sg13g2/libs.ref
foreach {v f} [list tt $P/ez130_8t/lib/ez130_8t_tt_1p20v_25c.lib.gz ss $P/ez130_8t/lib/ez130_8t_ss_1p08v_125c.lib.gz \
    s32 $P/sg13g2_sram/lib/RM_IHPSG13_1P_512x32_c2_bm_bist_slow_1p08V_125C.lib.gz s32b $P/sg13g2_sram/lib/RM_IHPSG13_1P_1024x32_c2_bm_bist_slow_1p08V_125C.lib.gz s16 $P/sg13g2_sram/lib/RM_IHPSG13_1P_256x16_c2_bm_bist_slow_1p08V_125C.lib.gz] {
  set g out/lib/[file rootname [file tail $f]]; if {![file exists $g]} { exec gzip -dc $f > $g.[pid]; file rename -force $g.[pid] $g }; set $v $g }
set excl {}; set fp [open syn/ez_exclude.cells]; foreach l [split [read $fp] "\n"] { set l [string trim $l]; if {$l ne "" && ![string match "#*" $l]} { lappend excl $l } }; close $fp
set fp [open $tt]; set cells [regexp -all -inline {\n\s*cell\s*\(\s*"?([A-Za-z0-9_]+)"?\s*\)} [read $fp]]; close $fp
if {[info exists ::env(XDU)]} { lappend excl {*}$::env(XDU) }
set du {}; foreach {_ c} $cells { foreach p $excl { if {[string match $p $c]} { lappend du -dont_use $c; break } } }
plugin -i slang
read_liberty -lib $tt
read_liberty -lib $s32 ; read_liberty -lib $s32b ; read_liberty -lib $s16
set files [concat rtl/core/rv_pkg.sv [lsearch -all -inline -not [lsort [glob rtl/core/*.sv]] rtl/core/rv_pkg.sv] [lsort [glob rtl/soc/*.sv]] {*}[lsort [glob rtl/nice/*.sv]] rtl/top/chip.sv [expr {$top eq "mini" ? "mini/mini.sv" : ""}]]
read_slang --threads 1 --keep-hierarchy --top $top -DISSUE_W=3 {*}[expr {[info exists ::env(VDEF)] ? [split $::env(VDEF)] : {}}] {*}$files
hierarchy -check -top $top
yosys proc -noopt ; opt_clean ; tee -q -o $out/mem.txt stat -width
# FLAT=1：先展平再映射。默认分模块映射：ABC 不知道 SRAM 的数据很晚才到，整片一起映射时会把它后面的逻辑当成很闲，
# 换成又小又慢的结构。各模块分开，每个都按自己最长的路径优化；常数和没用的口用 opt_hier 传过模块边界
if {[info exists ::env(FLAT)] && $::env(FLAT)} { flatten } else {
  yosys proc ; opt_hier ; opt -full ; opt_hier ; opt -full ; opt_clean -purge
}
synth -top $top -run coarse:fine
if {![info exists ::env(FLAT)] || !$::env(FLAT)} { opt_hier ; opt -full ; opt_hier ; opt -full }
# -noabc：synth 自带的那遍通用 abc（还有 dc2）会把快速进位链改写成逐位进位，32 位加法从 1.8 ns 变成 5.4 ns
synth -top $top -noabc -run fine:check
clockgate -pos CGX3 E:CK:ECK -min_net_size 8
dfflegalize -cell \$_DFF_P_ 01 ; techmap -map syn/ez_dff.v
opt -purge
# 不给 -constr：给了 ABC 会自己插缓冲，大扇出的线插成一长串，每级 0.4 ns。缓冲和单元大小都留给布局以后按真实距离来定
set abcs [list -script [expr {[info exists ::env(ABCS)] && $::env(ABCS) ne "" ? $::env(ABCS) : "syn/abc_nf.script"}]]
abc -liberty $ss -D $::env(TNS_PS) {*}$abcs {*}$du
flatten ; opt_clean -purge
opt_clean -purge ; setundef -zero
hilomap -singleton -hicell TIEHI Y -locell TIELO Y
splitnets ; insbuf -buf BUFX2 A Y ; opt_clean -purge
yosys rename -wire -suffix _reg t:DFF*
tee -o $out/check.txt check -mapped
tee -q -o $out/stat.txt stat -liberty $tt
write_verilog -noattr -noexpr -nohex -nodec $out/net.v
