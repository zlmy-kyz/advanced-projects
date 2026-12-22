// PYNQ-Z2 顶层：125MHz 输入时钟 → MMCM → CPU 时钟；串口接 40 针树莓派接口；BTN0 = 复位
// CPU 频率 = 8000 / CLK_DIV8 MHz（VCO 固定 1000MHz，输出分频 = CLK_DIV8 / 8）：80 → 100MHz，96 → 83.3MHz，72 → 111.1MHz
module fpga_top #(
  parameter int CLK_DIV8 = 80,
  parameter int BAUD     = 921600
) (
  input  logic       clk125,
  input  logic [3:0] btn,
  input  logic [1:0] sw,
  output logic [3:0] led,
  output logic       uart_tx,                 // 40 针接口 37 脚，接 USB 转 TTL 模块的 RXD
  input  logic       uart_rx                  // 40 针接口 35 脚，接 USB 转 TTL 模块的 TXD
);
  localparam logic [31:0] CLK_HZ = 32'(64'd8_000_000_000 / 64'(CLK_DIV8));
  logic fb, fb_b, clk_u, clk, locked;
  MMCME2_BASE #(
    .CLKIN1_PERIOD(8.0), .CLKFBOUT_MULT_F(8.0), .DIVCLK_DIVIDE(1), .CLKOUT0_DIVIDE_F(CLK_DIV8 / 8.0)
  ) u_mmcm (
    .CLKIN1(clk125), .CLKFBIN(fb_b), .CLKFBOUT(fb), .CLKFBOUTB(), .CLKOUT0(clk_u), .CLKOUT0B(),
    .CLKOUT1(), .CLKOUT1B(), .CLKOUT2(), .CLKOUT2B(), .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
    .LOCKED(locked), .PWRDWN(1'b0), .RST(1'b0));
  BUFG u_bfb (.I(fb), .O(fb_b));
  BUFG u_bck (.I(clk_u), .O(clk));

  // 复位：马上生效，在时钟沿上释放；再打一拍给大扇出用
  (* ASYNC_REG = "TRUE" *) logic [3:0] rsync = '1;
  logic rst = 1'b1;
  logic arst;
  assign arst = btn[0] | ~locked;
  always_ff @(posedge clk or posedge arst)
    if (arst) rsync <= '1; else rsync <= {rsync[2:0], 1'b0};
  always_ff @(posedge clk) rst <= rsync[3];

  soc #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) u_soc (
    .clk, .rst, .uart_rxd(uart_rx), .uart_txd(uart_tx), .btn, .sw, .led,
    .trc(), .trc_trap(), .trc_trap_pc(), .trc_trap_cause(), .trc_lwb(), .trc_lwb_rd(), .trc_lwb_data());
endmodule
