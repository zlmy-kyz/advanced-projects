// SoC 顶层（和 FPGA 型号无关）
//   0x0200_0000  CLINT     0x1000_0000  UART     0x1000_1000  GPIO / 系统信息
//   0x8000_0000  RAM 256KB，最顶上 4KB 是串口下载程序，复位从那里开始
module soc import rv_pkg::*; #(
  parameter logic [31:0] CLK_HZ   = 100_000_000,
  parameter int          BAUD     = 115200,
  parameter logic [31:0] RESET_PC = 32'h8003_F000
) (
  input  logic          clk, rst,
  input  logic          uart_rxd,
  output logic          uart_txd,
  input  logic [3:0]    btn,
  input  logic [1:0]    sw,
  output logic [3:0]    led,
  output trace_t [W-1:0] trc,
  output logic          trc_trap,
  output logic [31:0]   trc_trap_pc,
  output logic [5:0]    trc_trap_cause,
  output logic          trc_lwb,
  output logic [4:0]    trc_lwb_rd,
  output logic [31:0]   trc_lwb_data
);
  logic [3:0][RAM_AW-5:0] im_addr;
  logic [3:0][31:0]       im_rdata;
  logic [3:0][3:0]        dm_we;
  logic [RAM_AW-3:0]      dm_addr;
  logic [31:0]            dm_wdata;
  logic [3:0][31:0]       dm_q;
  tcm u_ram (.*);

  logic                   bus_req, bus_we, bus_ack;
  logic [31:0]            bus_addr, bus_wdata, bus_rdata;
  logic [3:0]             bus_wstrb;
  logic                   nice_req_valid, nice_req_ready, nice_rsp_valid, nice_rsp_ready;
  logic                   nice_mem_req_valid, nice_mem_req_ready, nice_mem_req_read, nice_mem_rsp_valid, nice_mem_rsp_ready;
  logic [31:0]            nice_req_inst, nice_req_rs1, nice_req_rs2, nice_rsp_rdat, nice_mem_req_addr, nice_mem_req_wdata, nice_mem_rsp_rdata;
  logic [ITAGW-1:0]       nice_req_itag, nice_rsp_itag;
  logic [3:0]             nice_mem_req_wmask;
  logic                   msip, mtip, meip;
  logic [63:0]            mtime;
  core #(.RESET_PC(RESET_PC)) u_core (.*);
  nice_sobel u_nice (.*);

  logic [2:0]        psel, pready;
  logic              penable, pwrite;
  logic [31:0]       paddr, pwdata;
  logic [3:0]        pstrb;
  logic [2:0][31:0]  prdata;
  apb_bridge #(.N(3),
    .BASE({32'h0200_0000, 32'h1000_1000, 32'h1000_0000}),
    .MASK({32'hFFFF_0000, 32'hFFFF_F000, 32'hFFFF_F000})) u_apb (
    .clk, .rst, .req(bus_req), .we(bus_we), .addr(bus_addr), .wdata(bus_wdata), .wstrb(bus_wstrb), .ack(bus_ack), .rdata(bus_rdata),
    .psel, .penable, .pwrite, .paddr, .pwdata, .pstrb, .pready, .prdata);
  // 随频率变的常数只有两个：可读的频率值、串口分频的复位值。放进带初值、不许优化的寄存器，综合出来的网表就和频率无关，
  // 布完线以后还能换频率（改 MMCM 分频和这些初值，见 fpga/flow.tcl 的 ap_retarget）
  (* dont_touch = "true" *) logic [31:0] k_hz  = CLK_HZ;
  (* dont_touch = "true" *) logic [15:0] k_div = 16'((int'(CLK_HZ) + BAUD / 2) / BAUD - 1);
  always_ff @(posedge clk) begin k_hz <= k_hz; k_div <= k_div; end
  uart u_uart (.clk, .rst, .div_rst(k_div), .psel(psel[0]), .penable, .pwrite, .paddr(paddr[7:0]), .pwdata, .pready(pready[0]), .prdata(prdata[0]),
    .rxd(uart_rxd), .txd(uart_txd), .irq(meip));
  gpio u_gpio (.clk, .rst, .clk_hz(k_hz), .psel(psel[1]), .penable, .pwrite, .paddr(paddr[7:0]), .pwdata, .pready(pready[1]), .prdata(prdata[1]), .btn, .sw, .led);
  clint u_clint (.clk, .rst, .psel(psel[2]), .penable, .pwrite, .paddr(paddr[15:0]), .pwdata, .pready(pready[2]), .prdata(prdata[2]), .msip, .mtip, .mtime);
endmodule
