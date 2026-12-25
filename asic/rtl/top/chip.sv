// 流片版顶层：时钟分两支、复位同步，SoC 去掉仿真用的跟踪口
module chip #(
  parameter logic [31:0] CLK_HZ = 100_000_000,       // 软件读得到的频率值，也决定串口分频的复位值
  parameter int          BAUD   = 115200,
  parameter int          NDLY   = 4                  // 触发器那支时钟多过几个延时单元
) (
  input  logic       clk, rst,
  input  logic       uart_rxd,
  output logic       uart_txd,
  input  logic [3:0] btn,
  input  logic [1:0] sw,
  output logic [3:0] led
);
  // SRAM 出数据要大半拍，送地址的路却有余量：让 SRAM 的时钟早到，两边就平了。
  // SRAM 直接接时钟入口，触发器的时钟树长在一串延时单元后面。还是同一个时钟，没有任何例外约束，每条路径照常查建立和保持时间。
  logic clk_c, clk_m;
  clk_delay #(.N(0)) u_cm (.i(clk), .o(clk_m));        // 两支各有一个根缓冲，建时钟树时是两个独立的网，互不拉齐
  clk_delay #(.N(NDLY)) u_cd (.i(clk), .o(clk_c));
  // 复位输入和时钟没有关系：先过两级同步，再打一拍给全芯片用
  logic [1:0] rs;
  logic       rst_q;
  always_ff @(posedge clk_c) begin rs <= {rs[0], rst}; rst_q <= rs[1]; end
  soc #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) u (.clk(clk_c), .rst(rst_q), .clk_m, .uart_rxd, .uart_txd, .btn, .sw, .led,
    .trc(), .trc_trap(), .trc_trap_pc(), .trc_trap_cause(), .trc_lwb(), .trc_lwb_rd(), .trc_lwb_data());
endmodule

module clk_delay #(parameter int N = 4) (input logic i, output logic o);
`ifdef SYNTHESIS
  logic [N:0] n;
  assign n[0] = i;
  for (genvar k = 0; k < N; k++) begin : g_d DLY1X2 u (.A(n[k]), .Y(n[k+1])); end
  BUFX16 u_b (.A(n[N]), .Y(o));
`else
  assign o = i;
`endif
endmodule
