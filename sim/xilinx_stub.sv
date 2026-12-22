// 板级仿真用的替身，只给 Verilator 用，不进综合
module MMCME2_BASE #(parameter real CLKIN1_PERIOD = 0, CLKFBOUT_MULT_F = 5, CLKOUT0_DIVIDE_F = 1, parameter int DIVCLK_DIVIDE = 1) (
  input logic CLKIN1, CLKFBIN, PWRDWN, RST,
  output logic CLKFBOUT, CLKFBOUTB, CLKOUT0, CLKOUT0B, CLKOUT1, CLKOUT1B, CLKOUT2, CLKOUT2B, CLKOUT3, CLKOUT3B, CLKOUT4, CLKOUT5, CLKOUT6, output logic LOCKED);
  logic [4:0] n = '0;
  assign CLKOUT0 = CLKIN1; assign CLKFBOUT = CLKIN1; assign LOCKED = n[4];
  assign {CLKFBOUTB, CLKOUT0B, CLKOUT1, CLKOUT1B, CLKOUT2, CLKOUT2B, CLKOUT3, CLKOUT3B, CLKOUT4, CLKOUT5, CLKOUT6} = '0;
  always_ff @(posedge CLKIN1) if (!n[4]) n <= n + 1'b1;
endmodule
module BUFG (input logic I, output logic O); assign O = I; endmodule
