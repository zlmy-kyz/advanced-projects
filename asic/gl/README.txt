Post-route netlist simulation (zero delay, random power-up state). gl_sim.sh builds a Verilator model of $RUN/chip.v with the EZ130 cells; the SRAMs are DPI models (sram_dpi.v, tb_gl.cpp).
The test bench writes the program straight into the SRAM model (back door) and shortens the UART divider; only the start command goes through the serial port.
The real serial download path was tested on the RTL (sim/), not on the netlist.
run_all.sh, run_sobel.sh run the programs, check.sh judges the outputs.
