# floorplan, macros, taps, power grid, pins, placement, repair. extra env: NET (netlist), DIE, DENS
source pnr/common.tcl
set D $::env(DIE); set DENS $::env(DENS)
read_lefs ; read_corners ; read_verilog $::env(NET) ; link_design $TOP ; dont_use ; constrain ; plan_skew ; rc
initialize_floorplan -die_area "0 0 $D $D" -core_area "20 20 [expr $D-20] [expr $D-20]" -site CoreSite
make_tracks
source $run/macros.tcl
cut_rows -halo_width_x 3 -halo_width_y 3
tapcell -endcap_master WELLTAP -tapcell_master WELLTAP -distance 33
source pnr/pdn.tcl
check_power_grid -net VDD ; check_power_grid -net VSS
# signal pins: clk in the middle gap of the top row, everything else in the gaps of the bottom row
if {$TOP eq "chip"} { set_io_pin_constraint -pin_names {clk} -region "top:[expr $D/2-250]-[expr $D/2-190]" }
place_pins -hor_layers Metal3 -ver_layers Metal2 -corner_avoidance 60 -min_distance 4
set_dont_touch [get_cells {u_cd.* u_cm.*}] ; puts "PNR clock delay cells: [llength [get_cells u_cd.*]]" 
write_db $run/fp.odb
if {[info exists ::env(FP_ONLY)]} { exit }
buffer_ports -inputs -outputs -buffer_cell BUFX4
# one placement from scratch without repeaters. Placing again with the repeaters in made the wires 40 % longer. env TD=1: timing driven
# (no -skip_io here: that is for placement before the pins are placed, and it silently switches timing and routability driven mode off)
set TIE [expr {[info exists ::env(TIE)] ? $::env(TIE) : 0}] ; if {$TIE} { source pnr/gates.tcl ; source pnr/ties.tcl ; share_ties $TIE }
# env CHD: cell density (%) allowed, or "soft" = repeaters only, in the two channels between the prediction tables and the RAM row (all the RAM and table pins there have to get out through them)
if {[info exists ::env(CHD)]} { set f [open $run/macros.tcl] ; set tx [read $f] ; close $f ; set hi 0 ; set lo 1e9 ; set xl 1e9 ; set xr 0
  foreach {- x y} [regexp -all -inline {g_256x16\.u\} -location \{([\d.]+) ([\d.]+)\}} $tx] { if {$y > $D/2} { set hi [expr {max($hi,$y)}] ; set xl [expr {min($xl,$x)}] } else { set lo [expr {min($lo,$y)}] ; set xr [expr {max($xr,$x)}] } }
  foreach r [list [list [expr {$xl-30}] [expr {$hi+118.78}] [expr {$D-20}] [expr {$D-20.2-3.4-336.46}]] [list 20 [expr {20.2+336.46}] [expr {$xr+236.8+30}] $lo]] { if {$::env(CHD) eq "soft"} { create_blockage -region $r -soft } else { create_blockage -region $r -max_density $::env(CHD) } ; puts "PNR channel blockage $r density $::env(CHD)" } }
eval global_placement -density $DENS [expr {[info exists ::env(USEGRT)] ? "-routability_use_grt" : ""}] [expr {[info exists ::env(RD)] && !$::env(RD) ? "" : "-routability_driven"}] [expr {[info exists ::env(TD)] && $::env(TD) ? "-timing_driven" : ""}]
if {$TIE} { share_ties $TIE }
write_db $run/p1.odb
exit
