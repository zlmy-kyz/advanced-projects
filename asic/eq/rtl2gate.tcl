# RTL -> generic gates with the same front end and the same yosys passes as syn/synth.tcl, but WITHOUT abc, clockgate and mapping: reference for the equivalence check
yosys -import
set P /foss/pdks/ihp-sg13g2/libs.ref
plugin -i slang
read_liberty -lib out/lib/RM_IHPSG13_1P_1024x32_c2_bm_bist_slow_1p08V_125C.lib
read_liberty -lib out/lib/RM_IHPSG13_1P_256x16_c2_bm_bist_slow_1p08V_125C.lib
read_liberty -lib out/lib/RM_IHPSG13_1P_512x32_c2_bm_bist_slow_1p08V_125C.lib
read_liberty -lib out/lib/ez130_8t_tt_1p20v_25c.lib
set files [concat rtl/core/rv_pkg.sv [lsearch -all -inline -not [lsort [glob rtl/core/*.sv]] rtl/core/rv_pkg.sv] [lsort [glob rtl/soc/*.sv]] {*}[lsort [glob rtl/nice/*.sv]] rtl/top/chip.sv]
read_slang --threads 1 --keep-hierarchy --top chip -DISSUE_W=3 {*}$files
hierarchy -check -top chip
yosys proc -noopt ; opt_clean
yosys proc ; opt_hier ; opt -full ; opt_hier ; opt -full ; opt_clean -purge
synth -top chip -run coarse:fine
opt_hier ; opt -full ; opt_hier ; opt -full
synth -top chip -noabc -run fine:check
dfflegalize -cell \$_DFF_P_ 01 ; techmap -map syn/ez_dff.v ; opt -purge
flatten ; opt_clean -purge ; setundef -zero
splitnets ; opt_clean -purge
yosys rename -wire -suffix _reg t:DFF*
stat
write_verilog -noattr -noexpr -nohex -nodec out/eq/rtl.v
