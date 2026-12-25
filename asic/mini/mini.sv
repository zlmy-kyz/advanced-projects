// 流程试跑用的小样：一块 SRAM 加一个乘法器，时钟也分两支
module mini (input logic clk, rst, input logic we, input logic [7:0] a, input logic [15:0] d, output logic [15:0] y);
  logic clk_c, clk_m; clk_delay #(.N(0)) u_cm (.i(clk), .o(clk_m)); clk_delay #(.N(2)) u_cd (.i(clk), .o(clk_c));
  logic we1; logic [7:0] a1; logic [15:0] d1, q; logic [31:0] acc, r;
  always_ff @(posedge clk_c) begin we1 <= we; a1 <= a; d1 <= d; acc <= rst ? '0 : acc + {q, d1}; y <= r[31:16] ^ r[15:0]; end
  sram_1p #(.AW(8), .DW(16)) u_ram (.clk(clk_m), .en(1'b1), .we(we1), .a(a1), .d(d1), .bm('1), .q(q));
  mul_unit u_mul (.clk(clk_c), .insn(32'h02000033), .a(acc), .b({q, a1, a1}), .y(r));
endmodule
