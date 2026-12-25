# power grid: TopMetal1 (vertical) + TopMetal2 (horizontal) over the whole chip, Metal1 rails for the cells.
# SRAM power pins are Metal4 stripes. Unrotated macros: Metal5 stripes across them, then up to TopMetal1.
# Rotated macros: their Metal4 stripes are horizontal, so TopMetal1 stripes cross them directly.
add_global_connection -net VDD -pin_pattern {^VDD$} -power
add_global_connection -net VSS -pin_pattern {^VSS$} -ground
add_global_connection -net VDD -pin_pattern {^VDD!$}
add_global_connection -net VDD -pin_pattern {^VDDARRAY!$}
add_global_connection -net VSS -pin_pattern {^VSS!$}
global_connect
set_voltage_domain -name CORE -power VDD -ground VSS
define_pdn_grid -name core -voltage_domain CORE -pins {TopMetal1 TopMetal2}
add_pdn_stripe -grid core -layer Metal1 -width 0.32 -followpins
add_pdn_stripe -grid core -layer TopMetal1 -width 2.4 -pitch 60 -offset 20 -spacing 2.4
add_pdn_stripe -grid core -layer TopMetal2 -width 4.0 -pitch 60 -offset 20 -spacing 3.0
add_pdn_connect -grid core -layers {Metal1 TopMetal1}
add_pdn_connect -grid core -layers {TopMetal1 TopMetal2}
define_pdn_grid -macro -name m_r0 -voltage_domain CORE -orient {R0 R180 MX MY} -halo {2 2} -default -grid_over_pg_pins
add_pdn_stripe -grid m_r0 -layer Metal5 -width 2.4 -pitch 18 -offset 4 -spacing 6.6
add_pdn_connect -grid m_r0 -layers {Metal4 Metal5}
add_pdn_connect -grid m_r0 -layers {Metal5 TopMetal1}
define_pdn_grid -macro -name m_r90 -voltage_domain CORE -orient {R90 R270 MXR90 MYR90} -halo {2 2} -default -grid_over_pg_pins
add_pdn_stripe -grid m_r90 -layer TopMetal1 -width 2.4 -pitch 18 -offset 4 -spacing 6.6
add_pdn_connect -grid m_r90 -layers {Metal4 TopMetal1}
add_pdn_connect -grid m_r90 -layers {TopMetal1 TopMetal2}
pdngen
